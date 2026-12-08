// Transport boundary: the engine never touches sockets or SSH directly.
// Everything goes through these traits, so tests can inject fakes and the
// production build can pick any SSH implementation.

///|
/// Capability set the engine needs from one multiplexed SSH connection.
/// Real implementations wrap an SSH client library; tests inject fakes.
pub trait SshClient {
  fn dial(Self, addr : String) -> Result[Unit, String]
  // Asks the server to bind `addr` and forward back (-R).
  fn listen_remote(Self, addr : String) -> Result[Unit, String]
  // Blocks until the connection is dead.
  fn wait(Self) -> Unit
  // Closes the connection.
  fn close(Self) -> Unit
}

///|
/// Connects and authenticates to a server. `secret` is the password or the
/// private key passphrase ("" when not needed).
pub trait Dialer {
  fn dial(Self, server : Server, secret : String) -> Result[&SshClient, String]
}

///|
/// A dialer that always fails. Handy as a placeholder when the manager is
/// only used for bookkeeping, and in tests that stub the transport.
pub struct FailingDialer {}

///|
pub fn FailingDialer::new() -> FailingDialer {
  FailingDialer::{ }
}

///|
impl Dialer for FailingDialer with fn dial(_self, _server, _secret) {
  Err("no dialer configured")
}
