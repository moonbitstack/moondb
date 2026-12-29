// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Streaming COPY IN / COPY OUT and `@moondb.AsyncBulkIngest` using PGCOPY binary format.

///|
/// A `COPY … TO STDOUT` stream.
pub struct PgCopyOut {
  conn : PgConn
  mut done : Bool
  mut rows : Int64
}

///|
/// Start a `COPY … TO STDOUT` and hand back the stream.
pub async fn PgConn::copy_out_stream(
  self : PgConn,
  sql : String,
) -> PgCopyOut raise DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moondb.DbError::QueryError(
      "a stream is still open on this connection; drain it or call close() first",
    )
  }
  self.send_statement(sql, []) |> ignore
  self.streaming = true
  { conn: self, done: false, rows: 0, }
}

///|
/// The next chunk of copied data, or `None` once the server has finished.
pub async fn PgCopyOut::read_chunk(self : PgCopyOut) -> Bytes? raise DbError {
  if self.done {
    return None
  }
  for ;; {
    let (tag, payload) = self.conn.read_message()
    match tag {
      // 'd' CopyData
      100 => return Some(payload)
      // 'c' CopyDone
      99 => ()
      // 'C' CommandComplete
      67 => {
        let r = ByteReader::new(payload)
        self.rows = command_tag_rows(r.cstring())
      }
      // 'Z' ReadyForQuery
      90 => {
        self.done = true
        self.conn.streaming = false
        return None
      }
      69 => {
        let detail = parse_error_detail(payload)
        self.done = true
        self.conn.streaming = false
        self.conn.drain_until_ready()
        raise @moondb.DbError::Server(detail)
      }
      83 => {
        let r = ByteReader::new(payload)
        self.conn.params.set(r.cstring(), r.cstring())
      }
      _ => ()
    }
  }
}

///|
/// How many rows the finished `COPY` reported, or `0` while it is still running.
pub fn PgCopyOut::rows(self : PgCopyOut) -> Int64 {
  self.rows
}

///|
/// Abandon the stream and drain until `ReadyForQuery`.
pub async fn PgCopyOut::cancel(self : PgCopyOut) -> Unit raise DbError {
  if !self.done {
    self.conn.drain_until_ready()
    self.done = true
    self.conn.streaming = false
  }
}

///|
/// Run a `COPY … TO STDOUT` and return everything it produced.
pub async fn PgConn::copy_out(
  self : PgConn,
  sql : String,
) -> Bytes raise DbError {
  let stream = self.copy_out_stream(sql)
  let out = Buffer()
  for ;; {
    match stream.read_chunk() {
      Some(chunk) => out.write_bytesview(chunk[:])
      None => break
    }
  }
  out.to_bytes()
}

///|
/// A `COPY … FROM STDIN` stream.
pub struct PgCopyIn {
  conn : PgConn
  mut done : Bool
  mut failed : Bool
}

///|
/// Start a `COPY … FROM STDIN`.
pub async fn PgConn::copy_in_stream(
  self : PgConn,
  sql : String,
) -> PgCopyIn raise DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moondb.DbError::QueryError(
      "a stream is still open on this connection; drain it or call close() first",
    )
  }
  self.send_statement(sql, []) |> ignore
  let (tag, payload) = self.read_message()
  match tag {
    // 'G' CopyInResponse
    71 => ()
    69 => {
      let detail = parse_error_detail(payload)
      self.drain_until_ready()
      raise @moondb.DbError::Server(detail)
    }
    _ =>
      raise @moondb.DbError::QueryError(
        "expected CopyInResponse from the server, got message type " +
        tag.to_string(),
      )
  }
  self.streaming = true
  { conn: self, done: false, failed: false, }
}

///|
/// Send one piece of COPY data.
pub async fn PgCopyIn::write_chunk(
  self : PgCopyIn,
  chunk : Bytes,
) -> Unit raise DbError {
  self.ensure_open()
  self.conn.write_all(build_copy_data(chunk))
}

///|
/// Close the stream (`CopyDone`) and return affected rows.
pub async fn PgCopyIn::finish(self : PgCopyIn) -> ExecResult raise DbError {
  self.ensure_open()
  self.done = true
  self.conn.write_all(build_copy_done())
  let mut command_tag = ""
  for ;; {
    let (tag, payload) = self.conn.read_message()
    match tag {
      67 => {
        let r = ByteReader::new(payload)
        command_tag = r.cstring()
      }
      90 => {
        self.conn.streaming = false
        return @moondb.ExecResult::{
          rows_affected: command_tag_rows(command_tag),
          last_insert_id: 0,
        }
      }
      69 => {
        let detail = parse_error_detail(payload)
        self.conn.streaming = false
        self.conn.drain_until_ready()
        raise @moondb.DbError::Server(detail)
      }
      83 => {
        let r = ByteReader::new(payload)
        self.conn.params.set(r.cstring(), r.cstring())
      }
      _ => ()
    }
  }
}

///|
/// Abort the load (`CopyFail` with `reason`) and drain until `ReadyForQuery`.
pub async fn PgCopyIn::fail(
  self : PgCopyIn,
  reason : String,
) -> Unit raise DbError {
  if self.done {
    return
  }
  self.done = true
  self.failed = true
  self.conn.write_all(build_copy_fail(reason))
  self.conn.drain_until_ready()
  self.conn.streaming = false
}

///|
fn PgCopyIn::ensure_open(self : PgCopyIn) -> Unit raise DbError {
  if self.done || self.failed {
    raise @moondb.DbError::QueryError("the COPY stream is already closed")
  }
}

///|
/// Run a `COPY … FROM STDIN`, streaming `data` in 64 KiB chunks.
pub async fn PgConn::copy_in(
  self : PgConn,
  sql : String,
  data : Bytes,
) -> @moondb.ExecResult raise DbError {
  let sink = self.copy_in_stream(sql)
  let chunk = 65536
  let mut off = 0
  while off < data.length() {
    let end = if off + chunk < data.length() {
      off + chunk
    } else {
      data.length()
    }
    sink.write_chunk(data[off:end].to_owned())
    off = end
  }
  sink.finish()
}

// --- PGCOPY binary AsyncBulkIngest ---------------------------------------------

///|
/// The 19-byte PostgreSQL binary COPY header:
/// `PGCOPY\n\377\r\n\0` + `flags = 0 (u32)` + `header_ext_len = 0 (u32)`.
pub fn pgcopy_header() -> Bytes {
  b"PGCOPY\n\xff\r\n\x00\x00\x00\x00\x00\x00\x00\x00\x00"
}

///|
/// The 2-byte PostgreSQL binary COPY trailer (`-1 : i16`).
pub fn pgcopy_trailer() -> Bytes {
  b"\xff\xff"
}

///|
/// Encode one `Value` as a binary `PGCOPY` cell (`None` for SQL `NULL`).
pub fn encode_pgcopy_cell(v : Value) -> Bytes? {
  match v {
    @moondb.Value::Null => None
    @moondb.Value::Bool(b) => Some(if b { b"\x01" } else { b"\x00" })
    @moondb.Value::Int(n) => {
      let buf = Buffer()
      @fixed.write_i32(buf, n)
      Some(buf.to_bytes())
    }
    @moondb.Value::Int64(n) => {
      let buf = Buffer()
      @fixed.write_i64(buf, n)
      Some(buf.to_bytes())
    }
    @moondb.Value::Float(f) => {
      let buf = Buffer()
      @fixed.write_i32(buf, f.reinterpret_as_int())
      Some(buf.to_bytes())
    }
    @moondb.Value::Double(d) => {
      let buf = Buffer()
      @fixed.write_f64(buf, d)
      Some(buf.to_bytes())
    }
    @moondb.Value::Text(s) => Some(@utf8.encode(s))
    @moondb.Value::Blob(b) => Some(b)
    @moondb.Value::Time(s) => Some(@utf8.encode(s))
    @moondb.Value::Numeric(s) => Some(@utf8.encode(s))
    @moondb.Value::Uuid(b) => Some(b)
    @moondb.Value::Json(s) => Some(@utf8.encode(s))
    @moondb.Value::Array(items) => Some(@utf8.encode(array_literal(items)))
    @moondb.Value::Vector(vec) => Some(encode_vector_binary(vec))
  }
}

///|
/// Encode one row as a binary `PGCOPY` tuple: `ncol : i16` followed by
/// `(len : i32, bytes)` cells (`-1` for `NULL`).
pub fn encode_pgcopy_row(row : Array[Value]) -> Bytes {
  let buf = Buffer()
  @fixed.write_i16(buf, row.length())
  for v in row {
    match encode_pgcopy_cell(v) {
      None => @fixed.write_i32(buf, -1)
      Some(bytes) => {
        @fixed.write_i32(buf, bytes.length())
        buf.write_bytesview(bytes[:])
      }
    }
  }
  buf.to_bytes()
}

///|
/// Streaming binary `PGCOPY` sink implementing `@moondb.AsyncBulkIngest`.
pub struct PgBulkIngest {
  sink : PgCopyIn
  mut finished : Bool
}

///|
/// Open a streaming binary `PGCOPY FROM STDIN (FORMAT binary)` bulk ingest sink
/// for `table` and optional `columns`.
pub async fn PgConn::bulk_ingest(
  self : PgConn,
  table : String,
  columns~ : Array[String] = [],
) -> PgBulkIngest raise DbError {
  let cols = if columns.is_empty() {
    ""
  } else {
    let quoted = columns.map(quote_ident)
    " (" + quoted.join(", ") + ")"
  }
  let sql = "COPY " + quote_ident(table) + cols + " FROM STDIN (FORMAT binary)"
  let sink = self.copy_in_stream(sql)
  sink.write_chunk(pgcopy_header())
  { sink, finished: false, }
}

///|
pub impl @moondb.AsyncBulkIngest for PgBulkIngest with fn write_row(
  self : PgBulkIngest,
  row : Array[Value],
) -> Unit raise DbError {
  if self.finished {
    raise @moondb.DbError::QueryError("bulk ingest stream is already closed")
  }
  self.sink.write_chunk(encode_pgcopy_row(row))
}

///|
pub impl @moondb.AsyncBulkIngest for PgBulkIngest with fn finish(
  self : PgBulkIngest,
) -> ExecResult raise DbError {
  if self.finished {
    raise @moondb.DbError::QueryError("bulk ingest stream is already closed")
  }
  self.finished = true
  self.sink.write_chunk(pgcopy_trailer())
  self.sink.finish()
}

///|
pub impl @moondb.AsyncBulkIngest for PgBulkIngest with fn abort(
  self : PgBulkIngest,
) -> Unit {
  if !self.finished {
    self.finished = true
    self.sink.fail("aborted by caller") catch {
      _ => ()
    }
  }
}
