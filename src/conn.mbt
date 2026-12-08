// Per-server shared connection state machine.
//
// One ServerConn multiplexes every rule of one SSH server over a single
// connection. The supervisor loop (dialing on a timer, keepalive) is driven
// by the host scheduler — this type only owns the transitions, the backoff
// arithmetic and the event/log emission, all synchronous and testable.
//
// Transition map (methods are the only legal moves):
//   Idle -> Connecting                       (supervisor starts an attempt)
//   Connecting -> Connected                  (dial succeeded)
//   Connecting -> Reconnecting               (dial failed; backoff grows)
//   Connected -> Reconnecting                (connection lost; quick retry)
//   Reconnecting -> Connecting               (supervisor retries)
//   Reconnecting | Connected -> Stopped      (supervisor shut down)

///|
const MIN_BACKOFF_MS : Int32 = 1000

///|
const MAX_BACKOFF_MS : Int32 = 30000

///|
/// Backoff growth without jitter: double, capped at MAX_BACKOFF_MS.
/// Jitter is added by the supervisor before sleeping (needs randomness).
fn next_backoff_base_ms(current : Int32) -> Int32 {
  let doubled = current * 2
  if doubled > MAX_BACKOFF_MS {
    MAX_BACKOFF_MS
  } else {
    doubled
  }
}

///|
/// Manages the shared connection for one SSH server.
pub struct ServerConn {
  mgr : Manager
  server_id : String
  server_name : String
  mut state : ConnState
  mut last_error : String
  mut backoff_ms : Int32
  mut refs : Int32
}

///|
/// Creates a conn in Idle state with the minimum backoff.
pub fn ServerConn::new(
  mgr : Manager,
  server_id : String,
  server_name : String,
) -> ServerConn {
  {
    mgr,
    server_id,
    server_name,
    state: Idle,
    last_error: "",
    backoff_ms: MIN_BACKOFF_MS,
    refs: 0,
  }
}

///|
/// Registers a rule on this connection (refcount).
fn ServerConn::add_rule(self : ServerConn) -> Unit {
  self.refs = self.refs + 1
}

///|
/// Detaches a rule from this connection. When the last rule leaves, the
/// connection stops and is removed from the manager's registry. Idempotent
/// for an already-stopped conn (no duplicate Stopped event).
fn ServerConn::remove_rule(self : ServerConn) -> Unit {
  self.refs = self.refs - 1
  if self.refs <= 0 && self.state != Stopped {
    self.stop()
    self.mgr.drop_conn(self.server_id)
  }
}

///|
/// Records a transition, updates last_error when a reason is given, and
/// emits the Conn event.
fn ServerConn::transition(
  self : ServerConn,
  state~ : ConnState,
  message~ : String = "",
) -> Unit {
  self.state = state
  if message != "" {
    self.last_error = message
  }
  self.mgr.emit_conn_event(server_id=self.server_id, state~, message~)
}

///|
/// Supervisor starts a dial attempt.
fn ServerConn::set_connecting(self : ServerConn) -> Unit {
  self.transition(state=Connecting)
}

///|
/// Dial succeeded: backoff resets to minimum, quick retry applies from here.
pub fn ServerConn::on_connected(self : ServerConn) -> Unit {
  self.backoff_ms = MIN_BACKOFF_MS
  self.transition(state=Connected)
  self.mgr.log("server " + self.server_name + " connected")
}

///|
/// Dial failed: stays in Reconnecting, returns the delay (ms) the
/// supervisor should wait before the next attempt (backoff advances for
/// the attempt after that).
pub fn ServerConn::on_dial_failed(self : ServerConn, reason : String) -> Int32 {
  let delay = self.backoff_ms
  self.transition(state=Reconnecting, message=reason)
  self.mgr.log(
    "server " +
    self.server_name +
    " connect failed: " +
    reason +
    " (retry in " +
    delay.to_string() +
    "ms)",
  )
  self.backoff_ms = next_backoff_base_ms(delay)
  delay
}

///|
/// An established connection died: quick retry at the minimum backoff,
/// returns the delay (ms) for the supervisor.
pub fn ServerConn::on_connection_lost(
  self : ServerConn,
  reason : String,
) -> Int32 {
  self.transition(state=Reconnecting, message=reason)
  self.mgr.log(
    "server " + self.server_name + " disconnected: " + reason + ", reconnecting",
  )
  MIN_BACKOFF_MS
}

///|
/// Supervisor shut down: closes the bookkeeping and emits a final Stopped
/// event (unlike the Go original, which stayed silent on teardown).
pub fn ServerConn::stop(self : ServerConn) -> Unit {
  self.transition(state=Stopped)
}

///|
test "backoff doubling is capped" {
  assert_eq(next_backoff_base_ms(1000), 2000)
  assert_eq(next_backoff_base_ms(2000), 4000)
  assert_eq(next_backoff_base_ms(4000), 8000)
  assert_eq(next_backoff_base_ms(8000), 16000)
  assert_eq(next_backoff_base_ms(16000), 30000)
  assert_eq(next_backoff_base_ms(30000), 30000)
}

///|
test "connection lifecycle transitions" {
  let events : Array[Event] = []
  let m = Manager::new(FailingDialer::new(), fn(e) { events.push(e) })
  let c = ServerConn::new(m, "s1", "bastion")
  assert_eq(c.state, Idle)
  // dial attempt starts
  c.set_connecting()
  assert_eq(c.state, Connecting)
  // failure: reports current backoff as delay, then advances it
  let d1 = c.on_dial_failed("auth failed")
  assert_eq(d1, 1000)
  assert_eq(c.state, Reconnecting)
  assert_eq(c.last_error, "auth failed")
  assert_eq(c.backoff_ms, 2000)
  let d2 = c.on_dial_failed("network unreachable")
  assert_eq(d2, 2000)
  assert_eq(c.backoff_ms, 4000)
  // success: backoff resets, state Connected
  c.on_connected()
  assert_eq(c.state, Connected)
  assert_eq(c.backoff_ms, 1000)
  assert_eq(c.last_error, "network unreachable")
  // established connection lost: quick retry at minimum backoff
  let d3 = c.on_connection_lost("connection reset by peer")
  assert_eq(d3, 1000)
  assert_eq(c.state, Reconnecting)
  // final stop
  c.stop()
  assert_eq(c.state, Stopped)
  // conn events were emitted for every transition; log events interleaved
  let conn_states : Array[String] = []
  let mut log_count = 0
  for e in events {
    match e.kind {
      Conn => conn_states.push(e.state)
      Log => log_count = log_count + 1
      Rule => ()
    }
  }
  assert_eq(conn_states, [
    "connecting", "reconnecting", "reconnecting", "connected", "reconnecting", "stopped",
  ])
  assert_eq(log_count, 4)
}

///|
test "empty reason keeps previous last_error" {
  let events : Array[Event] = []
  let m = Manager::new(FailingDialer::new(), fn(e) { events.push(e) })
  let c = ServerConn::new(m, "s1", "bastion")
  c.set_connecting()
  let _ = c.on_dial_failed("boom")
  c.on_connected()
  // connected transition carries no message: last_error is preserved
  c.set_connecting()
  assert_eq(c.last_error, "boom")
}
