// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A statement PostgreSQL prepares once, on the server, and runs many times.
pub struct PgStmt {
  conn : PgConn
  name : String
  key : String
  translated : String
  text : String
  slots : Array[String]
  mut params : Array[Value]
  mut closed : Bool
  col_names : Array[String]
  col_oids : Array[Int32]
  formats : Array[Int32]
  binary : Bool
}

///|
/// Parse `sql` on the server (or reuse the cached statement with the same text) and
/// return the handle.
pub async fn PgConn::prepare_stmt(
  self : PgConn,
  sql : String,
  binary~ : Bool = false,
) -> PgStmt raise DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moondb.DbError::QueryError(
      "a query stream is still open on this connection; drain it or call close() before preparing",
    )
  }
  let named = @moondb.rewrite_named_spec(sql, @moondb.postgres_spec)
  let translated = if named.slots.is_empty() {
    translate_placeholders(sql)
  } else {
    named.sql
  }
  let key = translated
  let (name, fresh, evicted) = self.statement_for(key, translated)
  let mut described = ResultPlan::empty()
  if fresh || binary || evicted is Some(_) {
    let mut batch = match evicted {
      Some(old) => build_close_statement_msg(old)
      None => b""
    }
    if fresh {
      batch = concat_bytes(batch, build_parse_named(name, translated))
    }
    if binary {
      batch = concat_bytes(batch, build_describe_statement(name))
    }
    batch = concat_bytes(batch, build_sync())
    self.write_all(batch)
    if binary {
      described = self.read_describe().chosen(vector_oid=self.vector_oid)
    } else {
      self.read_until_ready()
    }
  }
  {
    conn: self,
    name,
    key,
    translated,
    text: sql,
    slots: named.slots,
    params: [],
    closed: false,
    col_names: described.names,
    col_oids: described.oids,
    formats: described.formats,
    binary,
  }
}

///|
async fn PgConn::read_until_ready(self : PgConn) -> Unit raise DbError {
  for ;; {
    let (tag, payload) = self.read_message()
    match tag {
      69 => {
        let detail = parse_error_detail(payload)
        self.drain_until_ready()
        raise @moondb.DbError::Server(detail)
      }
      90 => return
      _ => ()
    }
  }
}

///|
fn PgStmt::ensure_open(self : PgStmt) -> Unit raise DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
}

///|
async fn PgStmt::run(self : PgStmt) -> QueryOutcome raise DbError {
  self.ensure_open()
  if self.conn.closed {
    raise @moondb.DbError::Closed
  }
  if self.conn.streaming {
    raise @moondb.DbError::QueryError(
      "a query stream is still open on this connection; drain it or call close() first",
    )
  }
  let mut batch = build_bind_named(
    "",
    self.name,
    self.params,
    formats=self.formats,
  )
  if !self.binary {
    batch = concat_bytes(batch, build_describe_portal())
  }
  batch = concat_bytes(batch, build_execute())
  batch = concat_bytes(batch, build_sync())
  self.conn.write_all(batch)
  self.conn.read_results(self.plan())
}

///|
fn PgStmt::plan(self : PgStmt) -> ResultPlan? {
  if self.binary {
    Some(ResultPlan::{
      names: self.col_names,
      oids: self.col_oids,
      formats: self.formats,
    })
  } else {
    None
  }
}

///|
impl @moondb.AsyncStmt for PgStmt with fn bind(self, params) {
  self.ensure_open()
  self.params = params
}

///|
impl @moondb.AsyncStmt for PgStmt with fn execute(self) {
  let outcome = self.run()
  @moondb.ExecResult::{
    rows_affected: command_tag_rows(outcome.command_tag),
    last_insert_id: 0,
  }
}

///|
impl @moondb.AsyncStmt for PgStmt with fn query(self) {
  self.run().rows
}

///|
impl @moondb.AsyncStmt for PgStmt with fn query_stream(self) {
  self.ensure_open()
  if self.conn.streaming {
    raise @moondb.DbError::QueryError(
      "a query stream is still open on this connection; drain it or call close() first",
    )
  }
  let mut batch = build_bind_named(
    "",
    self.name,
    self.params,
    formats=self.formats,
  )
  if !self.binary {
    batch = concat_bytes(batch, build_describe_portal())
  }
  batch = concat_bytes(batch, build_execute())
  batch = concat_bytes(batch, build_sync())
  self.conn.write_all(batch)
  self.conn.streaming = true
  {
    conn: self.conn,
    col_names: self.col_names,
    col_oids: self.col_oids,
    formats: self.formats,
    done: false,
  }
}

///|
impl @moondb.AsyncStmt for PgStmt with fn close(self) {
  if !self.closed {
    self.closed = true
    self.conn.statements.invalidate(self.key) |> ignore
    if !self.conn.closed {
      self.conn.write_all(build_close_statement(self.name))
      self.conn.read_until_ready() catch {
        _ => ()
      }
    }
  }
}

///|
impl @moondb.AsyncStmt for PgStmt with fn sql(self) {
  self.text
}

///|
impl @moondb.AsyncStmt for PgStmt with fn params(self) {
  self.slots
}

///|
/// A server-side cursor: `DECLARE … CURSOR` opens it inside the current transaction.
pub struct PgCursor {
  conn : PgConn
  name : String
  batch : Int32
  mut exhausted : Bool
  mut closed : Bool
}

///|
/// Declare a cursor over `sql` inside the current transaction.
pub async fn PgConn::cursor(
  self : PgConn,
  sql : String,
  batch~ : Int32 = 256,
) -> PgCursor raise DbError {
  if batch <= 0 {
    raise @moondb.DbError::QueryError(
      "cursor batch size must be positive, got " + batch.to_string(),
    )
  }
  self.next_stmt += 1
  let name = "mc" + self.next_stmt.to_string()
  self.declare_cursor(name, translate_placeholders(sql))
  { conn: self, name, batch, exhausted: false, closed: false, }
}

///|
/// The next batch of rows, in order. An empty array means the cursor is exhausted.
pub async fn PgCursor::next_batch(self : PgCursor) -> Array[Row] raise DbError {
  if self.exhausted || self.closed {
    return []
  }
  let rows = self.conn.fetch_cursor(self.name, self.batch)
  if rows.length() < self.batch {
    self.exhausted = true
  }
  rows
}

///|
/// Close the cursor. Idempotent; a cursor also disappears with its transaction.
pub async fn PgCursor::close(self : PgCursor) -> Unit raise DbError {
  if self.closed {
    return
  }
  self.closed = true
  self.exhausted = true
  self.conn.close_cursor(self.name)
}
