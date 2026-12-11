// Manager: owns running rules and the per-server shared connections.
// Orchestration is event-driven and single-threaded by design: the host
// application drives the manager through method calls, and every state
// change is reported through the emit callback. Sockets and concurrency
// live behind the transport traits, not inside the manager.

///|
/// Manager owns running rules and the per-server shared connections.
pub struct Manager {
  dial : &Dialer
  emit : (Event) -> Unit
  rules : Map[String, RuleEntry]
  conns : Map[String, ServerConn]
}

///|
/// Bookkeeping for one started rule. Listener setup and connection
/// attachment are layered on by later slices.
pub struct RuleEntry {
  def : Rule
  state : RuleState
}

///|
/// Wires the engine.
///
/// `dial` is the SSH dialer (inject a stub in tests); `emit` receives every
/// engine event (pass a no-op to ignore).
pub fn Manager::new(dial : &Dialer, emit : (Event) -> Unit) -> Manager {
  let rules : Map[String, RuleEntry] = Map([], capacity=16)
  let conns : Map[String, ServerConn] = Map([], capacity=4)
  { dial, emit, rules, conns, }
}

///|
/// Returns the shared connection for `server`, creating it on first use.
pub fn Manager::ensure_conn(self : Manager, server : Server) -> ServerConn {
  match self.conns.get(server.id) {
    Some(conn) => conn
    None => {
      let conn = ServerConn::new(self, server.id, server.name)
      self.conns.set(server.id, conn)
      conn
    }
  }
}

///|
/// Forgets a stopped connection (called by ServerConn on last detach).
fn Manager::drop_conn(self : Manager, server_id : String) -> Unit {
  self.conns.remove(server_id)
}

///|
/// Starts one forwarding rule, establishing (or reusing) the shared
/// connection to `rule.server_id`.
pub fn Manager::start_rule(
  self : Manager,
  server : Server,
  rule : Rule,
) -> Result[Unit, String] {
  if server.id == "" {
    return Err("server requires id")
  }
  if rule.id == "" || rule.server_id == "" {
    return Err("rule requires id and server_id")
  }
  if rule.server_id != server.id {
    return Err("rule server_id must match the server id")
  }
  match rule.mode {
    Local | Dynamic =>
      if rule.local_port < 0 || rule.local_port > 65535 {
        return Err("rule local_port must be between 0 and 65535")
      }
    Remote =>
      if rule.remote_port < 0 || rule.remote_port > 65535 {
        return Err("rule remote_port must be between 0 and 65535")
      }
  }
  if self.rules.contains(rule.id) {
    return Err("rule is already running")
  }
  let conn = self.ensure_conn(server)
  self.rules.set(rule.id, { def: rule, state: Starting, })
  conn.add_rule()
  self.emit_rule_event(rule, state=Starting)
  Ok(())
}

///|
/// Stops a rule, detaches it from the shared connection, and releases the
/// connection when the last rule leaves. Listener teardown lands with the
/// transport slices.
pub fn Manager::stop_rule(self : Manager, id : String) -> Unit {
  match self.rules.remove_and_get(id) {
    Some(entry) => {
      match self.conns.get(entry.def.server_id) {
        Some(conn) => conn.remove_rule()
        None => ()
      }
      self.emit_rule_event(entry.def, state=Stopped)
    }
    None => ()
  }
}

///|
/// Stops every running rule.
pub fn Manager::stop_all(self : Manager) -> Unit {
  let ids = self.running_rules()
  for id in ids {
    self.stop_rule(id)
  }
}

///|
/// IDs of rules currently started.
pub fn Manager::running_rules(self : Manager) -> Array[String] {
  let ids : Array[String] = []
  for id in self.rules.keys() {
    ids.push(id)
  }
  ids
}

///|
/// Reports whether the rule is started.
pub fn Manager::is_rule_running(self : Manager, id : String) -> Bool {
  self.rules.contains(id)
}

///|
/// Current state of a started rule, or None when it is not running.
pub fn Manager::rule_state(self : Manager, id : String) -> RuleState? {
  match self.rules.get(id) {
    Some(entry) => Some(entry.state)
    None => None
  }
}

///|
test "start_rule rejects incomplete rules" {
  let m = Manager::new(FailingDialer::new(), fn(_event) {  })
  let server : Server = {
    id: "s1",
    name: "bastion",
    host: "10.0.0.1",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let bad : Rule = {
    id: "",
    server_id: "s1",
    name: "",
    mode: Local,
    local_host: "",
    local_port: 0,
    remote_host: "",
    remote_port: 0,
    auto_start: false,
  }
  assert_eq(m.start_rule(server, bad), Err("rule requires id and server_id"))
}

///|
test "start_rule validates server id, server_id match and ports" {
  let m = Manager::new(FailingDialer::new(), fn(_event) {  })
  let server : Server = {
    id: "s1",
    name: "bastion",
    host: "10.0.0.1",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let anonymous : Server = {
    id: "",
    name: "ghost",
    host: "10.0.0.9",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let rule : Rule = {
    id: "r1",
    server_id: "s1",
    name: "",
    mode: Local,
    local_host: "",
    local_port: 15432,
    remote_host: "db.internal",
    remote_port: 5432,
    auto_start: false,
  }
  assert_eq(m.start_rule(anonymous, rule), Err("server requires id"))
  let mismatched : Rule = { ..rule, server_id: "other", }
  assert_eq(
    m.start_rule(server, mismatched),
    Err("rule server_id must match the server id"),
  )
  let bad_local : Rule = { ..rule, local_port: -1, }
  assert_eq(
    m.start_rule(server, bad_local),
    Err("rule local_port must be between 0 and 65535"),
  )
  let bad_local2 : Rule = { ..rule, local_port: 65536, }
  assert_eq(
    m.start_rule(server, bad_local2),
    Err("rule local_port must be between 0 and 65535"),
  )
  let remote_rule : Rule = { ..rule, mode: Remote, }
  let bad_remote : Rule = { ..remote_rule, remote_port: -5, }
  assert_eq(
    m.start_rule(server, bad_remote),
    Err("rule remote_port must be between 0 and 65535"),
  )
  // port 0 stays legal everywhere: it means auto-assign
  let auto : Rule = { ..rule, local_port: 0, }
  assert_eq(m.start_rule(server, auto), Ok(()))
  m.stop_rule("r1")
}

///|
test "rule registry lifecycle" {
  let events : Array[Event] = []
  let m = Manager::new(FailingDialer::new(), fn(e) { events.push(e) })
  let server : Server = {
    id: "s1",
    name: "bastion",
    host: "10.0.0.1",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let rule : Rule = {
    id: "r1",
    server_id: "s1",
    name: "db",
    mode: Local,
    local_host: "127.0.0.1",
    local_port: 15432,
    remote_host: "db.internal",
    remote_port: 5432,
    auto_start: false,
  }
  assert_eq(m.start_rule(server, rule), Ok(()))
  assert_eq(m.is_rule_running("r1"), true)
  assert_eq(m.rule_state("r1"), Some(Starting))
  assert_eq(m.running_rules(), ["r1"])
  // duplicate start is rejected
  assert_eq(m.start_rule(server, rule), Err("rule is already running"))
  // stop emits an event and clears the registry
  m.stop_rule("r1")
  assert_eq(m.is_rule_running("r1"), false)
  assert_eq(m.rule_state("r1"), None)
  // stopping an unknown rule is a no-op
  m.stop_rule("r1")
  // three lifecycle events: rule starting, conn stopped (last rule gone),
  // rule stopped
  assert_eq(events.length(), 3)
  assert_eq(events[0].kind, Rule)
  assert_eq(events[0].server_id, "s1")
  assert_eq(events[0].rule_id, "r1")
  assert_eq(events[0].state, "starting")
  assert_eq(events[0].message, "")
  assert_eq(events[1].kind, Conn)
  assert_eq(events[1].state, "stopped")
  assert_eq(events[2].kind, Rule)
  assert_eq(events[2].server_id, "s1")
  assert_eq(events[2].rule_id, "r1")
  assert_eq(events[2].state, "stopped")
}

///|
test "rules share one connection per server; last detach drops it" {
  let events : Array[Event] = []
  let m = Manager::new(FailingDialer::new(), fn(e) { events.push(e) })
  let s1 : Server = {
    id: "s1",
    name: "bastion",
    host: "10.0.0.1",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let s2 : Server = {
    id: "s2",
    name: "edge",
    host: "10.0.0.2",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let rule_a : Rule = {
    id: "ra",
    server_id: "s1",
    name: "a",
    mode: Local,
    local_host: "",
    local_port: 10001,
    remote_host: "a.internal",
    remote_port: 80,
    auto_start: false,
  }
  let rule_b : Rule = {
    id: "rb",
    server_id: "s1",
    name: "b",
    mode: Local,
    local_host: "",
    local_port: 10002,
    remote_host: "b.internal",
    remote_port: 80,
    auto_start: false,
  }
  let rule_c : Rule = {
    id: "rc",
    server_id: "s2",
    name: "c",
    mode: Local,
    local_host: "",
    local_port: 10003,
    remote_host: "c.internal",
    remote_port: 80,
    auto_start: false,
  }
  assert_eq(m.start_rule(s1, rule_a), Ok(()))
  assert_eq(m.start_rule(s1, rule_b), Ok(()))
  assert_eq(m.start_rule(s2, rule_c), Ok(()))
  // two conns: s1 shared by ra+rb, s2 for rc
  assert_eq(m.conns.size(), 2)
  let c1 = m.ensure_conn(s1)
  let c2 = m.ensure_conn(s2)
  assert_eq(c1.refs, 2)
  assert_eq(c2.refs, 1)
  // stopping ra keeps the s1 conn alive for rb
  m.stop_rule("ra")
  assert_eq(m.conns.size(), 2)
  assert_eq(c1.refs, 1)
  // stopping rb stops and drops the s1 conn (last rule gone)
  m.stop_rule("rb")
  assert_eq(m.conns.size(), 1)
  assert_eq(c1.state, Stopped)
  // stopping rc stops and drops the s2 conn too
  m.stop_rule("rc")
  assert_eq(m.conns.size(), 0)
  assert_eq(c2.state, Stopped)
  // exactly one conn-stopped event per dropped conn
  let mut conn_stops = 0
  for e in events {
    if e.kind == Conn && e.state == "stopped" {
      conn_stops = conn_stops + 1
    }
  }
  assert_eq(conn_stops, 2)
}

///|
test "event stream ordering across rules and conns" {
  let wire : Array[String] = []
  let m = Manager::new(FailingDialer::new(), fn(e) {
    let kind = match e.kind {
      Conn => "conn"
      Rule => "rule"
      Log => "log"
    }
    wire.push(kind + ":" + e.state + ":" + e.rule_id)
  })
  let server : Server = {
    id: "s1",
    name: "bastion",
    host: "10.0.0.1",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let server2 : Server = {
    id: "s2",
    name: "edge",
    host: "10.0.0.2",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let base : Rule = {
    id: "ra",
    server_id: "s1",
    name: "",
    mode: Local,
    local_host: "",
    local_port: 10001,
    remote_host: "a.internal",
    remote_port: 80,
    auto_start: false,
  }
  let rule_b : Rule = { ..base, id: "rb", local_port: 10002, }
  let rule_c : Rule = { ..base, id: "rc", server_id: "s2", local_port: 10003, }
  assert_eq(m.start_rule(server, base), Ok(()))
  assert_eq(m.start_rule(server, rule_b), Ok(()))
  assert_eq(m.start_rule(server2, rule_c), Ok(()))
  // stop in a known order: the exact event sequence is deterministic
  m.stop_rule("ra")
  m.stop_rule("rb")
  m.stop_rule("rc")
  assert_eq(wire, [
    "rule:starting:ra", "rule:starting:rb", "rule:starting:rc", "rule:stopped:ra",
    "conn:stopped:", "rule:stopped:rb", "conn:stopped:", "rule:stopped:rc",
  ])
}

///|
test "stop_all clears every rule" {
  let m = Manager::new(FailingDialer::new(), fn(_event) {  })
  let server : Server = {
    id: "s1",
    name: "bastion",
    host: "10.0.0.1",
    port: 22,
    user: "root",
    auth: Password,
    key_path: "",
  }
  let rule_a : Rule = {
    id: "ra",
    server_id: "s1",
    name: "a",
    mode: Local,
    local_host: "",
    local_port: 10001,
    remote_host: "a.internal",
    remote_port: 80,
    auto_start: false,
  }
  let rule_b : Rule = {
    id: "rb",
    server_id: "s1",
    name: "b",
    mode: Dynamic,
    local_host: "",
    local_port: 1080,
    remote_host: "",
    remote_port: 0,
    auto_start: false,
  }
  assert_eq(m.start_rule(server, rule_a), Ok(()))
  assert_eq(m.start_rule(server, rule_b), Ok(()))
  m.stop_all()
  assert_eq(m.running_rules().length(), 0)
  assert_eq(m.is_rule_running("ra"), false)
  assert_eq(m.is_rule_running("rb"), false)
}
