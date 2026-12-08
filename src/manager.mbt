// Manager: owns running rules and the per-server shared connections.
// Skeleton scope: wiring and rule validation. Listener setup, per-server
// shared connections (keepalive / auto-reconnect) and forwarding loops are
// layered on the transport traits later.

///|
/// Manager owns running rules and the per-server shared connections.
pub struct Manager {
  dial : &Dialer
  emit : (Event) -> Unit
}

///|
/// Wires the engine.
///
/// `dial` is the SSH dialer (inject a stub in tests); `emit` receives every
/// engine event (pass a no-op to ignore).
pub fn Manager::new(dial : &Dialer, emit : (Event) -> Unit) -> Manager {
  { dial, emit, }
}

///|
/// Starts one forwarding rule, establishing (or reusing) the shared
/// connection to `rule.server_id`.
pub fn Manager::start_rule(
  self : Manager,
  server : Server,
  rule : Rule,
) -> Result[Unit, String] {
  if rule.id == "" || rule.server_id == "" {
    return Err("rule requires id and server_id")
  }
  ignore(server)
  ignore(self.dial)
  (self.emit)({
    kind: Log,
    server_id: rule.server_id,
    rule_id: rule.id,
    state: "starting",
    message: "",
  })
  Ok(())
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
