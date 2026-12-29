// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Streaming `INSERT INTO <table> (<columns>) FORMAT RowBinary` bulk handle.
pub struct ClickHouseBulkIngest {
  conn : ClickHouseConn
  table : String
  columns : Array[String]
  buf : Buffer
  mut rows : Int64
  mut finished : Bool
  mut aborted : Bool
}

///|
fn ClickHouseBulkIngest::new(
  conn : ClickHouseConn,
  table : String,
  columns : Array[String],
) -> ClickHouseBulkIngest {
  {
    conn,
    table,
    columns: columns.copy(),
    buf: Buffer(),
    rows: 0L,
    finished: false,
    aborted: false,
  }
}

///|
fn ClickHouseBulkIngest::insert_sql(self : ClickHouseBulkIngest) -> String {
  let sb = StringBuilder()
  sb.write_string("INSERT INTO ")
  sb.write_string(self.table)
  if !self.columns.is_empty() {
    sb.write_string(" (")
    for i in 0..<self.columns.length() {
      if i > 0 {
        sb.write_string(", ")
      }
      sb.write_string(self.columns[i])
    }
    sb.write_string(")")
  }
  sb.write_string(" FORMAT RowBinary")
  sb.to_string()
}

///|
pub fn ClickHouseBulkIngest::row_count(self : ClickHouseBulkIngest) -> Int64 {
  self.rows
}

///|
pub fn ClickHouseBulkIngest::payload(self : ClickHouseBulkIngest) -> Bytes {
  self.buf.to_bytes()
}

///|
pub impl @moondb.AsyncBulkIngest for ClickHouseBulkIngest with fn write_row(
  self,
  row,
) {
  if self.finished || self.aborted {
    raise @moondb.DbError::Closed
  }
  if !self.columns.is_empty() && row.length() != self.columns.length() {
    raise @moondb.DbError::TypeError(
      "bulk insert expected " +
      self.columns.length().to_string() +
      " values, got " +
      row.length().to_string(),
    )
  }
  for cell in row {
    encode_row_binary(self.buf, cell)
  }
  self.rows += 1L
}

///|
pub impl @moondb.AsyncBulkIngest for ClickHouseBulkIngest with fn finish(self) {
  if self.finished || self.aborted {
    raise @moondb.DbError::Closed
  }
  self.finished = true
  if self.rows == 0L {
    return { rows_affected: 0L, last_insert_id: 0L, }
  }
  let body = self.buf.to_bytes()
  let response = self.conn.post_raw(
    self.conn.bulk_path(self.insert_sql()),
    body,
    content_type="application/octet-stream",
  )
  let written = written_rows(response)
  {
    rows_affected: if written > 0L {
      written
    } else {
      self.rows
    },
    last_insert_id: 0L,
  }
}

///|
pub impl @moondb.AsyncBulkIngest for ClickHouseBulkIngest with fn abort(self) {
  self.aborted = true
  self.buf.reset()
}

///|
pub extend ClickHouseBulkIngest with @moondb.AsyncBulkIngest::{
  write_row,
  write_batch,
  write_columns,
  finish,
  abort,
}
