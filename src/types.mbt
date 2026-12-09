// Core data model: SSH servers, forwarding rules, lifecycle states, events.

///|
/// Authentication method for an SSH server.
#derive(Eq, Debug)
pub enum AuthMethod {
  Password
  Key
}

///|
const DEFAULT_SSH_PORT : Int32 = 22

///|
/// One SSH server (e.g. a bastion host).
///
/// Secrets (password / key passphrase) are intentionally not part of this
/// struct; they are resolved by the host application at connect time and
/// handed to the `Dialer`.
#derive(Eq, Debug)
pub(all) struct Server {
  id : String
  name : String
  host : String
  port : Int32
  user : String
  auth : AuthMethod
  key_path : String
}

///|
/// "host:port" to dial; an unset port (0) means the default SSH port.
pub fn Server::host_port(self : Server) -> String {
  let port = if self.port == 0 { DEFAULT_SSH_PORT } else { self.port }
  self.host + ":" + port.to_string()
}

///|
/// Forwarding rule mode.
#derive(Eq, Debug)
pub enum RuleMode {
  // -L: listen on local_host:local_port, forward to remote_host:remote_port
  // (resolved on the server).
  Local
  // -R: the server binds remote_host:remote_port and forwards back to
  // local_host:local_port.
  Remote
  // -D: local SOCKS5 proxy listening on local_host:local_port.
  Dynamic
}

///|
/// One forwarding rule.
#derive(Eq, Debug)
pub(all) struct Rule {
  id : String
  server_id : String
  name : String
  mode : RuleMode
  local_host : String
  local_port : Int32
  remote_host : String
  remote_port : Int32
  auto_start : Bool
}

///|
/// "host:port" to listen on locally (-L / -D). An empty host means
/// 127.0.0.1; port 0 asks the OS for a free port.
pub fn Rule::local_bind_addr(self : Rule) -> String {
  let host = if self.local_host == "" { "127.0.0.1" } else { self.local_host }
  host + ":" + self.local_port.to_string()
}

///|
/// "host:port" bound on the server side (-R listen address). An empty host
/// means 127.0.0.1 on the server; port 0 lets the server assign one.
pub fn Rule::remote_addr(self : Rule) -> String {
  let host = if self.remote_host == "" { "127.0.0.1" } else { self.remote_host }
  host + ":" + self.remote_port.to_string()
}

///|
/// Lifecycle state of a per-server shared connection.
#derive(Eq, Debug)
pub enum ConnState {
  Idle
  Connecting
  Connected
  Reconnecting
  Stopped
}

///|
/// Wire-format name used in the `state` field of Conn events.
pub fn ConnState::slug(self : ConnState) -> String {
  match self {
    ConnState::Idle => "idle"
    ConnState::Connecting => "connecting"
    ConnState::Connected => "connected"
    ConnState::Reconnecting => "reconnecting"
    ConnState::Stopped => "stopped"
  }
}

///|
/// Lifecycle state of a single forwarding rule.
#derive(Eq, Debug)
pub enum RuleState {
  Stopped
  Starting
  Running
  Failed
}

///|
/// Wire-format name used in the `state` field of Rule events.
pub fn RuleState::slug(self : RuleState) -> String {
  match self {
    RuleState::Starting => "starting"
    RuleState::Running => "running"
    RuleState::Stopped => "stopped"
    RuleState::Failed => "failed"
  }
}

///|
#derive(Eq, Debug)
pub enum EventKind {
  Conn
  Rule
  Log
}

///|
/// The engine's only outbound notification channel. The host application
/// subscribes by passing an emit callback to `Manager::new`.
///
/// Field policy:
/// - `kind` — Conn: shared-connection lifecycle; Rule: forwarding-rule
///   lifecycle; Log: human-readable operational message.
/// - `state` — wire-format slug (`ConnState::slug` / `RuleState::slug`),
///   "" for Log events.
/// - `message` — human-readable detail, "" when there is nothing to add.
///
/// Events carry no timestamp: they are delivered synchronously inside the
/// emit callback, so the host can stamp arrival time losslessly.
#derive(Eq, Debug)
pub(all) struct Event {
  kind : EventKind
  server_id : String
  rule_id : String
  state : String
  message : String
}

///|
test "server and rule literals" {
  let server : Server = {
    id: "s1",
    name: "bastion",
    host: "10.0.0.1",
    port: 22,
    user: "root",
    auth: Key,
    key_path: "",
  }
  let rule : Rule = {
    id: "r1",
    server_id: server.id,
    name: "db",
    mode: Local,
    local_host: "127.0.0.1",
    local_port: 5432,
    remote_host: "db.internal",
    remote_port: 5432,
    auto_start: false,
  }
  assert_eq(rule.mode, Local)
  assert_eq(rule.server_id, "s1")
}

///|
test "state slugs" {
  assert_eq(RuleState::slug(RuleState::Starting), "starting")
  assert_eq(RuleState::slug(RuleState::Running), "running")
  assert_eq(RuleState::slug(RuleState::Stopped), "stopped")
  assert_eq(RuleState::slug(RuleState::Failed), "failed")
  assert_eq(ConnState::slug(ConnState::Idle), "idle")
  assert_eq(ConnState::slug(ConnState::Connecting), "connecting")
  assert_eq(ConnState::slug(ConnState::Connected), "connected")
  assert_eq(ConnState::slug(ConnState::Reconnecting), "reconnecting")
  assert_eq(ConnState::slug(ConnState::Stopped), "stopped")
}

///|
test "address helpers" {
  let unset : Server = {
    id: "s",
    name: "",
    host: "10.0.0.1",
    port: 0,
    user: "",
    auth: Password,
    key_path: "",
  }
  assert_eq(unset.host_port(), "10.0.0.1:22")
  let custom : Server = {
    id: "s",
    name: "",
    host: "10.0.0.1",
    port: 2222,
    user: "",
    auth: Password,
    key_path: "",
  }
  assert_eq(custom.host_port(), "10.0.0.1:2222")
  let rule : Rule = {
    id: "r",
    server_id: "s",
    name: "",
    mode: Local,
    local_host: "",
    local_port: 15432,
    remote_host: "",
    remote_port: 5432,
    auto_start: false,
  }
  assert_eq(rule.local_bind_addr(), "127.0.0.1:15432")
  assert_eq(rule.remote_addr(), "127.0.0.1:5432")
  let bound : Rule = {
    id: "r",
    server_id: "s",
    name: "",
    mode: Local,
    local_host: "192.168.1.10",
    local_port: 8080,
    remote_host: "db.internal",
    remote_port: 5432,
    auto_start: false,
  }
  assert_eq(bound.local_bind_addr(), "192.168.1.10:8080")
  assert_eq(bound.remote_addr(), "db.internal:5432")
}
