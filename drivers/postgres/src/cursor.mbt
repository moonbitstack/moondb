// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Streaming row cursor (`PgRowStream`) and server-side named cursor helpers.

///|
/// A forward-only cursor that reads a query's rows off the wire on demand instead
/// of buffering them.
pub struct PgRowStream {
  conn : PgConn
  mut col_names : Array[String]
  mut col_oids : Array[Int32]
  formats : Array[Int32]
  mut done : Bool
}

///|
/// Send `sql` (with bound `params`) and return a streaming cursor over its rows.
pub async fn PgConn::query_stream(
  self : PgConn,
  sql : String,
  params : Array[Value],
  binary~ : Bool = false,
) -> PgRowStream raise DbError {
  let plan = self.send_statement(sql, params, binary~)
  self.streaming = true
  let described = plan.unwrap_or(ResultPlan::empty())
  {
    conn: self,
    col_names: described.names,
    col_oids: described.oids,
    formats: described.formats,
    done: false,
  }
}

///|
/// The next row, or `None` once the result is exhausted.
pub async fn PgRowStream::next(self : PgRowStream) -> Row? raise DbError {
  if self.done {
    return None
  }
  for ;; {
    let (tag, payload) = self.conn.read_message()
    match tag {
      // 'T' RowDescription
      84 => {
        let parsed = Ok(parse_row_description(payload)) catch { e => Err(e) }
        match parsed {
          Ok(info) => {
            let (names, oids) = info
            self.col_names = names
            self.col_oids = oids
          }
          Err(e) => {
            self.conn.drain_until_ready()
            self.finish()
            raise e
          }
        }
      }
      // 'D' DataRow
      68 => {
        let parsed = Ok(
          parse_data_row(
            payload,
            self.col_names,
            self.col_oids,
            formats=self.formats,
            vector_oid=self.conn.vector_oid,
          ),
        ) catch {
          e => Err(e)
        }
        match parsed {
          Ok(row) => return Some(row)
          Err(e) => {
            self.conn.drain_until_ready()
            self.finish()
            raise e
          }
        }
      }
      // 'E' ErrorResponse
      69 => {
        let detail = parse_error_detail(payload)
        self.conn.drain_until_ready()
        self.finish()
        raise @moondb.DbError::Server(detail)
      }
      // 'Z' ReadyForQuery
      90 => {
        self.finish()
        return None
      }
      _ => ()
    }
  }
}

///|
fn PgRowStream::finish(self : PgRowStream) -> Unit {
  self.done = true
  self.conn.streaming = false
}

///|
/// Abandon the stream early, draining any unread response to ReadyForQuery.
pub async fn PgRowStream::close(self : PgRowStream) -> Unit raise DbError {
  if !self.done {
    self.conn.drain_until_ready()
    self.finish()
  }
}

///|
/// Declare a server-side cursor over `sql` inside the current transaction.
pub async fn PgConn::declare_cursor(
  self : PgConn,
  name : String,
  sql : String,
) -> Unit raise DbError {
  self.run_statement("DECLARE " + quote_ident(name) + " CURSOR FOR " + sql, [])
  |> ignore
}

///|
/// Fetch up to `count` rows forward from a declared cursor.
pub async fn PgConn::fetch_cursor(
  self : PgConn,
  name : String,
  count : Int32,
) -> Array[Row] raise DbError {
  let sql = "FETCH FORWARD " + count.to_string() + " FROM " + quote_ident(name)
  self.run_statement(sql, []).rows
}

///|
/// Close a declared cursor.
pub async fn PgConn::close_cursor(
  self : PgConn,
  name : String,
) -> Unit raise DbError {
  self.run_statement("CLOSE " + quote_ident(name), []) |> ignore
}
