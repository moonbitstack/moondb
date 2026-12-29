// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Unified high-throughput bulk ingestion contract converging `PGCOPY`,
/// `LOAD DATA`, `BulkLoadBCP`, ClickHouse native blocks, and DuckDB `Appender`.
pub(open) trait BulkIngest {
  fn write_row(Self, Array[Value]) -> Unit raise DbError
  fn write_batch(Self, ArrayView[Array[Value]]) -> Unit raise DbError = _
  fn write_columns(Self, Array[String], ArrayView[Array[Value]]) -> Unit raise DbError = _
  fn finish(Self) -> ExecResult raise DbError
  fn abort(Self) -> Unit
}

///|
impl BulkIngest with fn write_batch(self : Self, rows : ArrayView[Array[Value]]) -> Unit raise DbError {
  for row in rows {
    self.write_row(row)
  }
}

///|
impl BulkIngest with fn write_columns(
  self : Self,
  _columns : Array[String],
  cols : ArrayView[Array[Value]],
) -> Unit raise DbError {
  if cols.is_empty() {
    return
  }
  let width = cols.length()
  let nrows = cols[0].length()
  for c in 1..<width {
    if cols[c].length() != nrows {
      raise QueryError(
        "columnar bulk ingest length mismatch at column " + c.to_string(),
      )
    }
  }
  for r in 0..<nrows {
    let row : Array[Value] = Array::make(width, Null)
    for c in 0..<width {
      row[c] = cols[c][r]
    }
    self.write_row(row)
  }
}

///|
/// Asynchronous counterpart of `BulkIngest`.
pub(open) trait AsyncBulkIngest {
  async fn write_row(Self, Array[Value]) -> Unit raise DbError
  async fn write_batch(Self, ArrayView[Array[Value]]) -> Unit raise DbError = _
  async fn write_columns(Self, Array[String], ArrayView[Array[Value]]) -> Unit raise DbError = _
  async fn finish(Self) -> ExecResult raise DbError
  async fn abort(Self) -> Unit
}

///|
impl AsyncBulkIngest with fn write_batch(
  self : Self,
  rows : ArrayView[Array[Value]],
) -> Unit raise DbError {
  for row in rows {
    self.write_row(row)
  }
}

///|
impl AsyncBulkIngest with fn write_columns(
  self : Self,
  _columns : Array[String],
  cols : ArrayView[Array[Value]],
) -> Unit raise DbError {
  if cols.is_empty() {
    return
  }
  let width = cols.length()
  let nrows = cols[0].length()
  for c in 1..<width {
    if cols[c].length() != nrows {
      raise QueryError(
        "columnar bulk ingest length mismatch at column " + c.to_string(),
      )
    }
  }
  for r in 0..<nrows {
    let row : Array[Value] = Array::make(width, Null)
    for c in 0..<width {
      row[c] = cols[c][r]
    }
    self.write_row(row)
  }
}
