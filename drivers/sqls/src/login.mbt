// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Client-side TLS handshakes for TDS: both TDS 8.0 direct TLS (before any TDS byte) and
// TDS 7.x TLS wrapped inside prelogin packets.

///|
/// Run the client side of a TLS handshake whose records travel straight down the socket,
/// with no TDS packet around them. TDS 8.0 puts the whole session inside TLS from the first
/// byte, so there is no prelogin to carry the handshake and no header to frame it.
async fn TdsWire::start_tls_direct(
  self : TdsWire,
  config : @tls.Client,
  host : String,
) -> Unit raise @moondb.DbError {
  let tls = @tls.Conn::client(
    config,
    host,
    rand=fn(n) {
      guard @env.rand(n) is Some(bytes) else { abort("no system entropy") }
      bytes
    },
    now=(@env.now() / 1000UL).reinterpret_as_int64(),
  ) catch {
    _ => raise @moondb.DbError::ConnectError("tds: cannot start a TLS session")
  }
  let mut out = tls.take()
  while out.length() > 0 {
    (self.sock : &@io.Writer).write(out) catch {
      _ =>
        raise @moondb.DbError::ConnectError(
          "tds: the connection closed during the TLS handshake",
        )
    }
    out = tls.take()
  }
  while !tls.is_connected() {
    let cipher = (self.sock : &@io.Reader).read_some(max_len=16384) catch {
      _ => None
    }
    match cipher {
      None =>
        raise @moondb.DbError::ConnectError(
          "tds: the server closed during the TLS handshake",
        )
      Some(bytes) => {
        tls.receive(bytes[:]) catch {
          _ =>
            raise @moondb.DbError::ConnectError(
              "tds: the server's TLS handshake was rejected",
            )
        }
        out = tls.take()
        while out.length() > 0 {
          (self.sock : &@io.Writer).write(out) catch {
            _ =>
              raise @moondb.DbError::ConnectError(
                "tds: the connection closed during the TLS handshake",
              )
          }
          out = tls.take()
        }
      }
    }
  }
  self.pending = tls.read()
  self.tls = Some(tls)
}

///|
/// Run the client side of a TLS handshake, its records carried inside prelogin packets.
/// On return every TDS packet travels inside TLS.
async fn TdsWire::start_tls(
  self : TdsWire,
  config : @tls.Client,
  host : String,
) -> Unit raise @moondb.DbError {
  let tls = @tls.Conn::client(
    config,
    host,
    rand=fn(n) {
      guard @env.rand(n) is Some(bytes) else { abort("no system entropy") }
      bytes
    },
    now=(@env.now() / 1000UL).reinterpret_as_int64(),
  ) catch {
    _ => raise @moondb.DbError::ConnectError("tds: cannot start a TLS session")
  }
  let mut out = tls.take()
  while out.length() > 0 {
    self.send_packet(0x12, out, true)
    out = tls.take()
  }
  while !tls.is_connected() {
    let (_, _, body) = self.read_raw_packet()
    tls.receive(body[:]) catch {
      _ =>
        raise @moondb.DbError::ConnectError(
          "tds: the server's TLS handshake was rejected",
        )
    }
    out = tls.take()
    while out.length() > 0 {
      self.send_packet(0x12, out, true)
      out = tls.take()
    }
  }
  // Anything the handshake left decrypted belongs to the first message.
  let leftover = tls.read()
  self.pending = leftover
  self.tls = Some(tls)
}
