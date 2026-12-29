// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Handshake authentication exchange and server quoting-mode negotiation.

///|
/// Ask the server how it reads string literals and what the connection charset is,
/// and refuse the connection when the pair is one this driver cannot escape safely.
async fn MysqlConn::learn_quoting(self : MysqlConn) -> Unit {
  let rows = self.query("SELECT @@sql_mode, @@character_set_connection", [])
  guard rows.length() > 0 else { return }
  let mode_text = match rows[0].values[0] {
    Text(t) => t
    _ => ""
  }
  let charset = match rows[0].values[1] {
    Text(t) => t
    _ => ""
  }
  if mode_text.contains("NO_BACKSLASH_ESCAPES") {
    self.quote_mode = @moonmysql.QuoteMode::DoubleQuote
    return
  }
  for unsafe_cs in ["gbk", "big5", "sjis", "cp932", "gb18030"] {
    if charset == unsafe_cs {
      raise @moonmysql.ProtocolError(
        "connection charset '" +
        charset +
        "' cannot be escaped safely without NO_BACKSLASH_ESCAPES or prepared statements",
      )
    }
  }
}

///|
/// Send the HandshakeResponse41 for `user`/`password`/`database`, carrying
/// `CLIENT_SSL` when the connection runs over TLS.
async fn MysqlConn::send_handshake_response(
  self : MysqlConn,
  handshake : @moonmysql.Handshake,
  user : String,
  pw : Bytes,
  database : String,
  ssl~ : Bool,
  charset~ : Int32,
) -> Unit {
  let response = @moonmysql.build_handshake_response(
    handshake,
    user,
    pw,
    database,
    ssl~,
    charset~,
  )
  self.write_packet(self.seq + 1, response)
}

///|
/// The authentication exchange after the handshake response, run under
/// [`connect`]'s close-on-error guard.
async fn MysqlConn::finish_auth(
  self : MysqlConn,
  handshake : @moonmysql.Handshake,
  pw : Bytes,
  tls : Bool,
) -> Unit {
  let auth = self.read_packet()
  if @moonmysql.is_err_packet(auth) {
    raise @moonmysql.parse_err(auth)
  }
  if @moonmysql.is_ok_packet(auth) {
    return
  }
  if @moonmysql.is_auth_switch_request(auth) {
    let (plugin, new_salt) = @moonmysql.parse_auth_switch_request(auth)
    if plugin == "mysql_native_password" || plugin == "" {
      self.write_packet(
        self.seq + 1,
        @moonmysql.native_password_scramble(pw, new_salt),
      )
      expect_ok_or_err(self.read_packet())
      return
    }
    if plugin == "caching_sha2_password" {
      self.write_packet(
        self.seq + 1,
        @moonmysql.caching_sha2_scramble(pw, new_salt),
      )
      self.finish_caching_sha2(pw, new_salt, self.read_packet(), tls)
      return
    }
    if plugin == "client_ed25519" {
      let nonce = @moonmysql.parse_ed25519_challenge(auth)
      self.write_packet(
        self.seq + 1,
        @moonmysql.mariadb_ed25519_response(pw, nonce),
      )
      expect_ok_or_err(self.read_packet())
      return
    }
    raise @moonmysql.UnsupportedError(
      "server requested auth-switch to '" +
      plugin +
      "'; only mysql_native_password, caching_sha2_password and client_ed25519 are implemented",
    )
  }
  if auth.length() >= 1 && auth[0].to_int() == 0x01 {
    self.finish_caching_sha2(pw, handshake.salt, auth, tls)
    return
  }
  raise @moonmysql.UnsupportedError("unexpected packet during authentication")
}

///|
/// Drive the caching_sha2_password exchange to completion given the server's
/// AuthMoreData reply to the fast scramble.
async fn MysqlConn::finish_caching_sha2(
  self : MysqlConn,
  pw : Bytes,
  nonce : Bytes,
  more_data : Bytes,
  tls : Bool,
) -> Unit {
  guard more_data.length() >= 2 && more_data[0].to_int() == 0x01 else {
    raise @moonmysql.ProtocolError("caching_sha2: expected AuthMoreData")
  }
  match more_data[1].to_int() {
    0x03 => expect_ok_or_err(self.read_packet()) // fast auth success
    0x04 =>
      if tls {
        let pwz = Buffer()
        pwz.write_bytesview(pw[:])
        pwz.write_byte(b'\x00')
        self.write_packet(self.seq + 1, pwz.to_bytes())
        expect_ok_or_err(self.read_packet())
      } else {
        self.write_packet(self.seq + 1, b"\x02")
        let key_pkt = self.read_packet()
        guard key_pkt.length() >= 1 && key_pkt[0].to_int() == 0x01 else {
          raise @moonmysql.ProtocolError("caching_sha2: expected public key")
        }
        let pem = @moonmysql.bytes_to_string(key_pkt[1:].to_owned())
        let seed = match @env.rand(20) {
          Some(b) => b
          None => raise @moonmysql.ProtocolError("no CSPRNG for the OAEP seed")
        }
        let token = @moonmysql.caching_sha2_full_auth_token(
          pw, nonce, pem, seed,
        )
        self.write_packet(self.seq + 1, token)
        expect_ok_or_err(self.read_packet())
      }
    other =>
      raise @moonmysql.ProtocolError(
        "caching_sha2: unexpected status " + other.to_string(),
      )
  }
}

///|
/// A terminal auth packet must be OK (success) or ERR (raise).
fn expect_ok_or_err(pkt : Bytes) -> Unit raise @moonmysql.MysqlError {
  if @moonmysql.is_err_packet(pkt) {
    raise @moonmysql.parse_err(pkt)
  }
  if @moonmysql.is_ok_packet(pkt) {
    return
  }
  raise @moonmysql.ProtocolError("unexpected packet after auth")
}
