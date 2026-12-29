// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Savepoint-backed bulk writer implementing `@moondb.BulkIngest`.
///
/// Opens a unique savepoint so bulk ingestion is atomic both standalone and
/// nested inside an existing transaction. `finish` releases the savepoint and
/// finalises the compiled statement; `abort` rolls back to the savepoint.
pub struct SqliteBulkIngest {
  driver : SqliteDriver
  st : Int64
  savepoint : String
  mut count : Int64
  mut active : Bool
}

///|
/// Start a bulk ingest using a parameterised `INSERT` (or `REPLACE`) statement.
pub fn SqliteDriver::bulk_ingest(
  self : SqliteDriver,
  sql : String,
) -> SqliteBulkIngest raise @moondb.DbError {
  self.ensure_open()
  self.next_sp = self.next_sp + 1
  let savepoint = "moonsqlite_bulk_" + self.next_sp.to_string()
  let st = ffi_prepare(self.handle, @utf8.encode(sql))
  if st == 0L {
    raise_sqlite(self.handle)
  }
  let rc = ffi_exec(self.handle, @utf8.encode("SAVEPOINT " + savepoint))
  if rc != 0 {
    ffi_finalize(st) |> ignore
    raise_sqlite(self.handle)
  }
  { driver: self, st, savepoint, count: 0L, active: true, }
}

///|
/// Start a bulk ingest into `table` for the given `columns`.
pub fn SqliteDriver::bulk_insert(
  self : SqliteDriver,
  table : String,
  columns : Array[String],
) -> SqliteBulkIngest raise @moondb.DbError {
  if columns.is_empty() {
    raise @moondb.DbError::QueryError(
      "bulk_insert requires at least one column",
    )
  }
  let quoted_cols : Array[String] = []
  let placeholders : Array[String] = []
  for col in columns {
    quoted_cols.push(@moondb.sqlite_spec.quote_ident(col))
    placeholders.push("?")
  }
  let sql = "INSERT INTO " +
    @moondb.sqlite_spec.quote_ident(table) +
    " (" +
    quoted_cols.join(", ") +
    ") VALUES (" +
    placeholders.join(", ") +
    ")"
  self.bulk_ingest(sql)
}

///|
pub impl @moondb.BulkIngest for SqliteBulkIngest with fn write_row(self, row) {
  if !self.active {
    raise @moondb.DbError::Closed
  }
  ffi_reset(self.st) |> ignore
  ffi_clear_bindings(self.st) |> ignore
  bind_params(self.st, row)
  let rc = ffi_step(self.st)
  if rc != sqlite_done && rc != sqlite_row {
    raise_sqlite(self.driver.handle)
  }
  self.count = self.count + 1L
}

///|
pub impl @moondb.BulkIngest for SqliteBulkIngest with fn finish(self) {
  if !self.active {
    raise @moondb.DbError::Closed
  }
  self.active = false
  ffi_finalize(self.st) |> ignore
  let rc = ffi_exec(
    self.driver.handle,
    @utf8.encode("RELEASE SAVEPOINT " + self.savepoint),
  )
  if rc != 0 {
    raise_sqlite(self.driver.handle)
  }
  {
    rows_affected: self.count,
    last_insert_id: ffi_last_id(self.driver.handle),
  }
}

///|
pub impl @moondb.BulkIngest for SqliteBulkIngest with fn abort(self) {
  if self.active {
    self.active = false
    ffi_finalize(self.st) |> ignore
    ffi_exec(
      self.driver.handle,
      @utf8.encode("ROLLBACK TO SAVEPOINT " + self.savepoint),
    )
    |> ignore
    ffi_exec(
      self.driver.handle,
      @utf8.encode("RELEASE SAVEPOINT " + self.savepoint),
    )
    |> ignore
  }
}

///|
pub extend SqliteBulkIngest with @moondb.BulkIngest::{
  write_row,
  write_batch,
  write_columns,
  finish,
  abort,
}
