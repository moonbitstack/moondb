// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// High-throughput transactional bulk appender implementing `@moondb.BulkIngest`
/// over both native and js DuckDB backends.
pub struct DuckdbAppender {
  driver : DuckdbDriver
  table : String
  mut columns : Array[String]
  mut buffer : Array[Array[@moondb.Value]]
  batch_size : Int32
  mut rows_written : Int64
  mut in_txn : Bool
  mut closed : Bool
}

///|
/// Open a bulk appender targeting `table` on `driver`.
pub fn DuckdbDriver::appender(
  self : DuckdbDriver,
  table : String,
  batch_size~ : Int32 = 1024,
) -> DuckdbAppender raise @moondb.DbError {
  DuckdbAppender::new(self, table, batch_size~)
}

///|
/// Construct a bulk appender targeting `table` on `driver`.
pub fn DuckdbAppender::new(
  driver : DuckdbDriver,
  table : String,
  batch_size~ : Int32 = 1024,
) -> DuckdbAppender raise @moondb.DbError {
  driver.ensure_open()
  if table.is_empty() {
    raise @moondb.DbError::QueryError("appender table name must not be empty")
  }
  if batch_size <= 0 {
    raise @moondb.DbError::QueryError("appender batch_size must be positive")
  }
  {
    driver,
    table,
    columns: [],
    buffer: [],
    batch_size,
    rows_written: 0L,
    in_txn: false,
    closed: false,
  }
}

///|
pub fn DuckdbAppender::table(self : DuckdbAppender) -> String {
  self.table
}

///|
pub fn DuckdbAppender::row_count(self : DuckdbAppender) -> Int64 {
  self.rows_written
}

///|
pub fn DuckdbAppender::is_closed(self : DuckdbAppender) -> Bool {
  self.closed
}

///|
fn DuckdbAppender::ensure_open(
  self : DuckdbAppender,
) -> Unit raise @moondb.DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  self.driver.ensure_open()
}

///|
fn DuckdbAppender::ensure_txn(
  self : DuckdbAppender,
) -> Unit raise @moondb.DbError {
  if !self.in_txn {
    self.driver.begin()
    self.in_txn = true
  }
}

///|
fn build_insert_sql(
  table : String,
  columns : Array[String],
  width : Int32,
  row_count : Int32,
) -> String {
  let sb = StringBuilder()
  sb.write_string("INSERT INTO ")
  sb.write_string(@moondb.duckdb_spec.quote_ident(table))
  if !columns.is_empty() {
    sb.write_string(" (")
    for c = 0; c < columns.length(); c = c + 1 {
      if c > 0 {
        sb.write_string(", ")
      }
      sb.write_string(@moondb.duckdb_spec.quote_ident(columns[c]))
    }
    sb.write_char(')')
  }
  sb.write_string(" VALUES ")
  for r = 0; r < row_count; r = r + 1 {
    if r > 0 {
      sb.write_string(", ")
    }
    sb.write_char('(')
    for c = 0; c < width; c = c + 1 {
      if c > 0 {
        sb.write_string(", ")
      }
      sb.write_char('?')
    }
    sb.write_char(')')
  }
  sb.to_string()
}

///|
fn DuckdbAppender::flush(self : DuckdbAppender) -> Unit raise @moondb.DbError {
  if self.buffer.is_empty() {
    return
  }
  self.ensure_txn()
  let width = self.buffer[0].length()
  let count = self.buffer.length()
  if width == 0 {
    self.buffer = []
    return
  }
  let params : Array[@moondb.Value] = []
  for r = 0; r < count; r = r + 1 {
    let row = self.buffer[r]
    if row.length() != width {
      raise @moondb.DbError::QueryError(
        "appender row width mismatch at row " + r.to_string(),
      )
    }
    for c = 0; c < width; c = c + 1 {
      params.push(row[c])
    }
  }
  let sql = build_insert_sql(self.table, self.columns, width, count)
  let stmt = DuckdbStmt::new(self.driver.handle, sql)
  stmt.bind(params)
  errdefer stmt.close()
  stmt.execute() |> ignore
  stmt.close()
  self.rows_written += count.to_int64()
  self.buffer = []
}

///|
pub impl @moondb.BulkIngest for DuckdbAppender with fn write_row(self, row) {
  self.ensure_open()
  self.buffer.push(row)
  if self.buffer.length() >= self.batch_size {
    self.flush()
  }
}

///|
pub impl @moondb.BulkIngest for DuckdbAppender with fn write_columns(
  self,
  columns,
  cols,
) {
  self.ensure_open()
  if self.rows_written == 0L && self.buffer.is_empty() && !columns.is_empty() {
    self.columns = columns
  }
  if cols.is_empty() {
    return
  }
  let width = cols.length()
  let nrows = cols[0].length()
  for c = 1; c < width; c = c + 1 {
    if cols[c].length() != nrows {
      raise @moondb.DbError::QueryError(
        "columnar bulk ingest length mismatch at column " + c.to_string(),
      )
    }
  }
  for r = 0; r < nrows; r = r + 1 {
    let row : Array[@moondb.Value] = Array::make(width, @moondb.Value::Null)
    for c = 0; c < width; c = c + 1 {
      row[c] = cols[c][r]
    }
    self.write_row(row)
  }
}

///|
pub impl @moondb.BulkIngest for DuckdbAppender with fn finish(self) {
  self.ensure_open()
  errdefer self.abort()
  self.flush()
  if self.in_txn {
    self.driver.commit()
    self.in_txn = false
  }
  self.closed = true
  { rows_affected: self.rows_written, last_insert_id: 0L, }
}

///|
pub impl @moondb.BulkIngest for DuckdbAppender with fn abort(self) {
  self.buffer = []
  if self.in_txn {
    self.driver.rollback() catch {
      _ => ()
    }
    self.in_txn = false
  }
  self.closed = true
}

///|
pub extend DuckdbAppender with @moondb.BulkIngest::{
  write_row,
  write_batch,
  write_columns,
  finish,
  abort,
}
