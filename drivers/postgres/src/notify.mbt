// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Asynchronous PostgreSQL LISTEN / NOTIFY channel support.

///|
/// Start listening on `channel`; `next_notification` then yields the payloads
/// other sessions send with `NOTIFY`.
pub async fn PgConn::listen(
  self : PgConn,
  channel : String,
) -> Unit raise DbError {
  self.run_statement("LISTEN " + quote_ident(channel), []) |> ignore
}

///|
/// Stop listening on `channel` (or every channel when `channel` is `"*"`).
pub async fn PgConn::unlisten(
  self : PgConn,
  channel : String,
) -> Unit raise DbError {
  let sql = if channel == "*" {
    "UNLISTEN *"
  } else {
    "UNLISTEN " + quote_ident(channel)
  }
  self.run_statement(sql, []) |> ignore
}

///|
/// Send a notification on `channel`, optionally carrying `payload`.
pub async fn PgConn::notify(
  self : PgConn,
  channel : String,
  payload~ : String = "",
) -> Unit raise DbError {
  let mut sql = "NOTIFY " + quote_ident(channel)
  if payload != "" {
    sql = sql + ", '" + escape_sql_literal(payload) + "'"
  }
  self.run_statement(sql, []) |> ignore
}

///|
/// Block until a notification arrives on a channel this connection listens on,
/// returning `(channel, payload)`.
pub async fn PgConn::next_notification(
  self : PgConn,
) -> (String, String) raise DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  for ;; {
    let (tag, payload) = self.read_message()
    match tag {
      // 'A' NotificationResponse: pid, channel, payload.
      65 => {
        let r = ByteReader::new(payload)
        r.i32() |> ignore
        return (r.cstring(), r.cstring())
      }
      69 => raise @moondb.DbError::Server(parse_error_detail(payload))
      83 => {
        let r = ByteReader::new(payload)
        self.params.set(r.cstring(), r.cstring())
      }
      _ => ()
    }
  }
}
