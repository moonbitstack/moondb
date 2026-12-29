// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Build a multi-row parameterized `INSERT INTO <table> (<cols>) VALUES ...`
/// statement with backtick-quoted identifiers.
pub fn build_batch_insert_sql(
  table : String,
  columns : Array[String],
  row_count : Int32,
) -> String raise @moondb.DbError {
  let tbl = table.trim().to_owned()
  guard !tbl.is_empty() else {
    raise @moondb.DbError::QueryError("table name must not be empty")
  }
  guard !columns.is_empty() else {
    raise @moondb.DbError::QueryError("columns must not be empty")
  }
  guard row_count > 0 else {
    raise @moondb.DbError::QueryError("row_count must be positive")
  }
  let quoted_cols : Array[String] = []
  let row_marks : Array[String] = []
  for col in columns {
    let trimmed = col.trim().to_owned()
    guard !trimmed.is_empty() else {
      raise @moondb.DbError::QueryError("column name must not be empty")
    }
    quoted_cols.push(@moondb.tidb_spec.quote_ident(trimmed))
    row_marks.push("?")
  }
  let tuple = "(" + row_marks.join(", ") + ")"
  let tuples : Array[String] = []
  for _ in 0..<row_count {
    tuples.push(tuple)
  }
  "INSERT INTO " +
  @moondb.tidb_spec.quote_ident(tbl) +
  " (" +
  quoted_cols.join(", ") +
  ") VALUES " +
  tuples.join(", ")
}

///|
/// Batched `AsyncBulkIngest` implementation for TiDB that encodes
/// `Value::Vector` values and flushes multi-row `INSERT` batches.
pub struct TidbBulkIngest {
  conn : TidbConn
  table : String
  columns : Array[String]
  batch_size : Int32
  staged : Array[Array[@moondb.Value]]
  mut total_rows : Int64
  mut closed : Bool
}

///|
pub fn TidbBulkIngest::new(
  conn : TidbConn,
  table : String,
  columns : Array[String],
  batch_size~ : Int32 = 500,
) -> TidbBulkIngest raise @moondb.DbError {
  let tbl = table.trim().to_owned()
  guard !tbl.is_empty() else {
    raise @moondb.DbError::QueryError("table name must not be empty")
  }
  guard !columns.is_empty() else {
    raise @moondb.DbError::QueryError("columns must not be empty")
  }
  guard batch_size > 0 else {
    raise @moondb.DbError::QueryError("batch_size must be positive")
  }
  {
    conn,
    table: tbl,
    columns,
    batch_size,
    staged: [],
    total_rows: 0L,
    closed: false,
  }
}

///|
async fn TidbBulkIngest::flush(
  self : TidbBulkIngest,
) -> Unit raise @moondb.DbError {
  if self.staged.is_empty() {
    return
  }
  let count = self.staged.length()
  let sql = build_batch_insert_sql(self.table, self.columns, count)
  let params : Array[@moondb.Value] = []
  for row in self.staged {
    for val in row {
      params.push(normalize_param(val))
    }
  }
  self.staged.clear()
  let res = self.conn.execute(sql, params)
  self.total_rows += res.rows_affected
}

///|
pub async fn TidbBulkIngest::write_row(
  self : TidbBulkIngest,
  row : Array[@moondb.Value],
) -> Unit raise @moondb.DbError {
  guard !self.closed else { raise @moondb.DbError::Closed }
  guard row.length() == self.columns.length() else {
    raise @moondb.DbError::QueryError(
      "row width \{row.length()} does not match column count \{self.columns.length()}",
    )
  }
  self.staged.push(row)
  if self.staged.length() >= self.batch_size {
    self.flush()
  }
}

///|
pub async fn TidbBulkIngest::finish(
  self : TidbBulkIngest,
) -> @moondb.ExecResult raise @moondb.DbError {
  guard !self.closed else { raise @moondb.DbError::Closed }
  self.flush()
  self.closed = true
  { rows_affected: self.total_rows, last_insert_id: 0L, }
}

///|
#warnings("-unused_async")
pub async fn TidbBulkIngest::abort(self : TidbBulkIngest) -> Unit {
  self.staged.clear()
  self.closed = true
}

///|
pub impl @moondb.AsyncBulkIngest for TidbBulkIngest with fn write_row(self, row) {
  self.write_row(row)
}

///|
pub impl @moondb.AsyncBulkIngest for TidbBulkIngest with fn finish(self) {
  self.finish()
}

///|
pub impl @moondb.AsyncBulkIngest for TidbBulkIngest with fn abort(self) {
  self.abort()
}
