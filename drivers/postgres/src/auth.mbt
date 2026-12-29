// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Startup authentication flow: trust, cleartext, MD5, and SASL SCRAM-SHA-256 / -PLUS.

///|
/// Drive the authentication + parameter phase until the first `ReadyForQuery`.
async fn PgConn::run_startup(
  self : PgConn,
  user : String,
  password : String,
  channel : Bytes?,
) -> Unit raise DbError {
  for ;; {
    let (tag, payload) = self.read_message()
    match tag {
      // 'R' Authentication
      82 => {
        let r = ByteReader::new(payload)
        let auth = r.i32()
        match auth {
          0 => () // AuthenticationOk — await ReadyForQuery
          3 => self.write_all(build_password(password)) // cleartext
          5 => {
            let salt = r.take(4)
            self.write_all(
              build_password(pg_md5_password(user, password, salt)),
            )
          }
          10 => self.run_sasl(password, r, channel)
          other =>
            raise @moondb.DbError::ConnectError(
              "unsupported authentication request \{other}",
            )
        }
      }
      // 'E' ErrorResponse
      69 =>
        raise @moondb.DbError::ConnectError(
          server_message(parse_error_detail(payload)),
        )
      // 'Z' ReadyForQuery
      90 => return
      // 'K' BackendKeyData — the pid/secret a CancelRequest quotes.
      75 => {
        let r = ByteReader::new(payload)
        self.pid = r.i32()
        self.secret = r.i32()
      }
      // 'S' ParameterStatus — a session setting the server reports.
      83 => {
        let r = ByteReader::new(payload)
        self.params.set(r.cstring(), r.cstring())
      }
      // 'N' NoticeResponse — ignore
      _ => ()
    }
  }
}

///|
/// SCRAM-SHA-256 / -PLUS SASL exchange (RFC 5802/7677 + PG protocol §55.3).
async fn PgConn::run_sasl(
  self : PgConn,
  password : String,
  mechs : ByteReader,
  channel : Bytes?,
) -> Unit raise DbError {
  let mut scram = false
  let mut plus = false
  for ;; {
    let m = mechs.cstring()
    if m == "" {
      break
    }
    if m == "SCRAM-SHA-256" {
      scram = true
    }
    if m == "SCRAM-SHA-256-PLUS" {
      plus = true
    }
  }
  let use_plus = channel is Some(_) && plus
  guard use_plus || scram else {
    raise @moondb.DbError::ConnectError(
      "server offers no SCRAM-SHA-256 SASL mechanism",
    )
  }
  let mech = if use_plus { "SCRAM-SHA-256-PLUS" } else { "SCRAM-SHA-256" }
  let gs2 = if use_plus { "p=tls-server-end-point,," } else { "n,," }
  let entropy = match @env.rand(18) {
    Some(b) => b
    None =>
      raise @moondb.DbError::ConnectError(
        "no CSPRNG for the SCRAM client nonce",
      )
  }
  let client_first_bare = "n=,r=" + @base64.encode(entropy)
  self.write_all(build_sasl_initial(mech, gs2 + client_first_bare))
  let server_first = self.read_sasl_message(11)
  let (client_final, want_sig) = scram_client_final(
    @utf8.encode(saslprep(password)),
    client_first_bare,
    server_first,
    gs2_header=gs2,
    cbind?=channel,
  )
  self.write_all(build_sasl_response(client_final))
  let server_final = self.read_sasl_message(12)
  guard server_final == "v=" + @base64.encode(want_sig) else {
    raise @moondb.DbError::ConnectError("SCRAM server signature mismatch")
  }
}

///|
/// Read the next backend message, require Authentication ('R') with SASL status
/// `want` (11 = SASLContinue, 12 = SASLFinal), and return its trailing bytes as
/// text.
async fn PgConn::read_sasl_message(
  self : PgConn,
  want : Int32,
) -> String raise DbError {
  let (tag, payload) = self.read_message()
  if tag == 69 {
    raise @moondb.DbError::ConnectError(
      server_message(parse_error_detail(payload)),
    )
  }
  guard tag == 82 else {
    raise @moondb.DbError::ConnectError(
      "protocol: expected Authentication during SASL",
    )
  }
  let r = ByteReader::new(payload)
  guard r.i32() == want else {
    raise @moondb.DbError::ConnectError(
      "protocol: unexpected SASL authentication code",
    )
  }
  utf8_decode(r.take(payload.length() - 4))
}
