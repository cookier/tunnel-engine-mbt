// Core data model: SSH servers, forwarding rules, lifecycle states, events.

///|
/// Authentication method for an SSH server.
#derive(Eq, Debug)
pub enum AuthMethod {
  Password
  Key
}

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
