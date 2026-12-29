// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Batched parameterized multi-row bulk ingestion implementing `@moondb.AsyncBulkIngest`.

///|
/// High-throughput buffered bulk writer for MySQL/MariaDB.
///
/// Batches incoming rows into multi-row parameterized `INSERT` statements executed
/// over the binary prepared-statement path, avoiding `LOCAL INFILE` security
/// restrictions while staying safe against SQL injection.
pub struct MysqlBulkIngest {
  conn : MysqlConn
  table : String
  columns : Array[String]
  batch_size : Int32
  buffer : Array[Array[@moondb.Value]]
  mut total_rows : Int64
  mut last_id : Int64
  mut finished : Bool
}

///|
/// Open a batched bulk writer targeting `table` and `columns`.
pub fn MysqlConn::bulk_ingest(
  self : MysqlConn,
  table : String,
  columns : Array[String],
  batch_size~ : Int32 = 256,
) -> MysqlBulkIngest {
  let bs = if batch_size < 1 { 1 } else { batch_size }
  {
    conn: self,
    table,
    columns,
    batch_size: bs,
    buffer: [],
    total_rows: 0L,
    last_id: 0L,
    finished: false,
  }
}

///|
fn build_batch_insert_sql(
  table : String,
  columns : Array[String],
  row_count : Int32,
) -> String {
  let sb = StringBuilder()
  sb.write_string("INSERT INTO ")
  sb.write_string(@moondb.mysql_spec.quote_ident(table))
  sb.write_string(" (")
  for i in 0..<columns.length() {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(@moondb.mysql_spec.quote_ident(columns[i]))
  }
  sb.write_string(") VALUES ")
  for r in 0..<row_count {
    if r > 0 {
      sb.write_string(", ")
    }
    sb.write_char('(')
    for c in 0..<columns.length() {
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
async fn MysqlBulkIngest::flush(
  self : MysqlBulkIngest,
) -> Unit raise @moondb.DbError {
  if self.buffer.is_empty() {
    return
  }
  let row_count = self.buffer.length()
  let sql = build_batch_insert_sql(self.table, self.columns, row_count)
  let params : Array[@moondb.Value] = []
  for row in self.buffer {
    for v in row {
      params.push(v)
    }
  }
  self.buffer.clear()
  let res = self.conn.execute(sql, params) catch { e => raise to_db_error(e) }
  self.total_rows += res.rows_affected
  if res.last_insert_id != 0L {
    self.last_id = res.last_insert_id
  }
}

///|
pub impl @moondb.AsyncBulkIngest for MysqlBulkIngest with fn write_row(
  self : MysqlBulkIngest,
  row : Array[@moondb.Value],
) -> Unit raise @moondb.DbError {
  if self.finished {
    raise @moondb.DbError::Closed
  }
  if row.length() != self.columns.length() {
    raise @moondb.DbError::QueryError(
      "bulk ingest row width mismatch: expected " +
      self.columns.length().to_string() +
      ", got " +
      row.length().to_string(),
    )
  }
  self.buffer.push(row)
  if self.buffer.length() >= self.batch_size {
    self.flush()
  }
}

///|
pub impl @moondb.AsyncBulkIngest for MysqlBulkIngest with fn finish(
  self : MysqlBulkIngest,
) -> @moondb.ExecResult raise @moondb.DbError {
  if self.finished {
    raise @moondb.DbError::Closed
  }
  self.flush()
  self.finished = true
  @moondb.ExecResult::{
    rows_affected: self.total_rows,
    last_insert_id: self.last_id,
  }
}

///|
pub impl @moondb.AsyncBulkIngest for MysqlBulkIngest with fn abort(
  self : MysqlBulkIngest,
) -> Unit {
  self.buffer.clear()
  self.finished = true
}
