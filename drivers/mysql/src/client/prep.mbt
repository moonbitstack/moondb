// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Server-side prepared statement lifecycle and bounded LRU cache integration.

///|
/// COM_STMT_PREPARE: allocate a server-side statement handle for `sql`.
async fn MysqlConn::compile(
  self : MysqlConn,
  sql : String,
) -> @moonmysql.StmtOk {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moonmysql.ProtocolError(
      "a query stream is still open on this connection",
    )
  }
  self.write_packet(0, @moonmysql.build_stmt_prepare(sql))
  let first = self.read_packet()
  if @moonmysql.is_err_packet(first) {
    raise @moonmysql.parse_err(first)
  }
  let ok = @moonmysql.parse_stmt_prepare_ok(first)
  for _ in 0..<ok.num_params {
    @moonmysql.parse_column_def(self.read_packet()) |> ignore
  }
  if ok.num_params > 0 {
    let eof = self.read_packet()
    guard @moonmysql.is_eof_packet(eof) else {
      raise @moonmysql.ProtocolError("expected EOF after statement parameters")
    }
  }
  for _ in 0..<ok.num_columns {
    @moonmysql.parse_column_def(self.read_packet()) |> ignore
  }
  if ok.num_columns > 0 {
    let eof = self.read_packet()
    guard @moonmysql.is_eof_packet(eof) else {
      raise @moonmysql.ProtocolError("expected EOF after statement columns")
    }
  }
  ok
}

///|
async fn MysqlConn::stmt_close(self : MysqlConn, id : Int32) -> Unit {
  self.write_packet(0, @moonmysql.build_stmt_close(id))
}

///|
async fn MysqlConn::acquire_stmt(self : MysqlConn, sql : String) -> Int32 {
  match self.stmt_cache.get(sql) {
    Some(id) => id
    None => {
      let ok = self.compile(sql)
      if self.stmt_cache.capacity() > 0 {
        match self.stmt_cache.put(sql, ok.id) {
          Some(evicted) => self.stmt_close(evicted)
          None => ()
        }
      }
      ok.id
    }
  }
}

///|
async fn MysqlConn::send_execute(
  self : MysqlConn,
  id : Int32,
  params : Array[@moondb.Value],
) -> Unit {
  let streamed = @moonmysql.long_data_params(params)
  for index in streamed {
    for slice in @moonmysql.long_data_slices(params, index) {
      self.write_packet(
        0,
        @moonmysql.build_stmt_send_long_data(id, index, slice),
      )
    }
  }
  self.write_packet(0, @moonmysql.build_stmt_execute(id, params, streamed~))
}

///|
async fn MysqlConn::read_prepared_rows(
  self : MysqlConn,
  id : Int32,
  params : Array[@moondb.Value],
) -> Array[@moondb.Row] {
  self.send_execute(id, params)
  let first = self.read_packet()
  if @moonmysql.is_err_packet(first) {
    raise @moonmysql.parse_err(first)
  }
  if @moonmysql.is_ok_packet(first) {
    return []
  }
  let reader = @moonmysql.PacketReader::new(first)
  let count = reader.lenenc_uint().to_int()
  let columns : Array[@moonmysql.ColumnDef] = []
  for _ in 0..<count {
    columns.push(@moonmysql.parse_column_def(self.read_packet()))
  }
  let after = self.read_packet()
  guard @moonmysql.is_eof_packet(after) else {
    raise @moonmysql.ProtocolError("expected EOF after result columns")
  }
  let rows : Array[@moondb.Row] = []
  for ;; {
    let p = self.read_packet()
    if @moonmysql.is_err_packet(p) {
      raise @moonmysql.parse_err(p)
    }
    if @moonmysql.is_eof_packet(p) {
      if @moonmysql.has_more_results(p) {
        raise @moonmysql.UnsupportedError(
          "the server returned more than one result set; run one statement per query",
        )
      }
      break
    }
    rows.push(@moonmysql.decode_binary_row(p, columns))
  }
  rows
}

///|
async fn MysqlConn::read_prepared_exec(
  self : MysqlConn,
  id : Int32,
  params : Array[@moondb.Value],
) -> @moondb.ExecResult {
  self.send_execute(id, params)
  let first = self.read_packet()
  if @moonmysql.is_err_packet(first) {
    raise @moonmysql.parse_err(first)
  }
  if !@moonmysql.is_ok_packet(first) {
    raise @moonmysql.ProtocolError(
      "execute() was given a row-returning statement; use query()",
    )
  }
  let ok = @moonmysql.parse_ok(first)
  @moondb.ExecResult::{
    rows_affected: ok.affected_rows,
    last_insert_id: ok.last_insert_id,
  }
}

///|
async fn MysqlConn::prepared_query(
  self : MysqlConn,
  sql : String,
  params : Array[@moondb.Value],
) -> Array[@moondb.Row] {
  let id = self.acquire_stmt(sql)
  if self.stmt_cache.capacity() == 0 {
    errdefer @async.protect_from_cancel(() => self.stmt_close(id))
    let rows = self.read_prepared_rows(id, params)
    self.stmt_close(id)
    return rows
  }
  self.read_prepared_rows(id, params)
}

///|
async fn MysqlConn::prepared_execute(
  self : MysqlConn,
  sql : String,
  params : Array[@moondb.Value],
) -> @moondb.ExecResult {
  let id = self.acquire_stmt(sql)
  if self.stmt_cache.capacity() == 0 {
    errdefer @async.protect_from_cancel(() => self.stmt_close(id))
    let result = self.read_prepared_exec(id, params)
    self.stmt_close(id)
    return result
  }
  self.read_prepared_exec(id, params)
}
