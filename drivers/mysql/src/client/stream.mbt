// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Streaming forward-only row cursor over a MySQL COM_QUERY result set.

///|
/// A forward-only cursor that reads a query's rows off the wire on demand instead
/// of buffering them (`mysql_use_result`).
pub struct MysqlRowStream {
  conn : MysqlConn
  columns : Array[@moonmysql.ColumnDef]
  mut pending : Bytes?
  mut done : Bool
}

///|
/// Send a row-returning statement and return a streaming cursor over its rows.
pub async fn MysqlConn::query_stream(
  self : MysqlConn,
  sql : String,
  params : Array[@moondb.Value],
) -> MysqlRowStream {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moonmysql.ProtocolError(
      "a query stream is still open on this connection; drain it or call close() first",
    )
  }
  let payload = Buffer()
  payload.write_byte(b'\x03') // COM_QUERY
  payload.write_bytesview(
    @moonmysql.bind_params(sql, params, mode=self.quote_mode)[:],
  )
  self.write_packet(0, payload.to_bytes())
  let first = self.read_packet()
  if @moonmysql.is_err_packet(first) {
    raise @moonmysql.parse_err(first)
  }
  if @moonmysql.is_ok_packet(first) {
    return { conn: self, columns: [], pending: None, done: true, }
  }
  if first.length() > 0 && first[0].to_int() == 0xFB {
    raise @moonmysql.UnsupportedError("LOCAL INFILE is not supported")
  }
  let reader = @moonmysql.PacketReader::new(first)
  let column_count = reader.lenenc_uint().to_int()
  let columns : Array[@moonmysql.ColumnDef] = []
  for _ in 0..<column_count {
    columns.push(@moonmysql.parse_column_def(self.read_packet()))
  }
  let after_columns = self.read_packet()
  if @moonmysql.is_err_packet(after_columns) {
    raise @moonmysql.parse_err(after_columns)
  }
  let pending = if @moonmysql.is_eof_packet(after_columns) {
    None
  } else {
    Some(after_columns)
  }
  self.streaming = true
  { conn: self, columns, pending, done: false, }
}

///|
/// The next row, or `None` at the EOF that ends the result set.
pub async fn MysqlRowStream::next(self : MysqlRowStream) -> @moondb.Row? {
  if self.done {
    return None
  }
  let packet = match self.pending {
    Some(p) => {
      self.pending = None
      p
    }
    None => self.conn.read_packet()
  }
  if @moonmysql.is_err_packet(packet) {
    self.finish()
    raise @moonmysql.parse_err(packet)
  }
  if @moonmysql.is_eof_packet(packet) {
    self.finish()
    if @moonmysql.has_more_results(packet) {
      raise @moonmysql.UnsupportedError(
        "the server returned more than one result set; run one statement per query",
      )
    }
    return None
  }
  Some(@moonmysql.build_text_rows(self.columns, [packet])[0])
}

///|
/// Mark the stream done and release the connection's streaming guard.
fn MysqlRowStream::finish(self : MysqlRowStream) -> Unit {
  self.done = true
  self.conn.streaming = false
}

///|
/// Abandon the stream early, draining any unread rows to the terminating EOF.
pub async fn MysqlRowStream::close(self : MysqlRowStream) -> Unit {
  if self.done {
    return
  }
  self.pending = None
  for ;; {
    let p = self.conn.read_packet()
    if @moonmysql.is_eof_packet(p) || @moonmysql.is_err_packet(p) {
      break
    }
  }
  self.finish()
}
