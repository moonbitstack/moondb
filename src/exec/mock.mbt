// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Dependency-free, in-memory reference `Driver` for tests across all targets.
pub struct MockDriver {
  mut rows : Array[@spec.Row]
  mut next_id : Int64
  savepoints : Array[Int32]
  named_savepoints : Array[(String, Int32)]
  mut closed : Bool
  custom_spec : @spec.DialectSpec?
}

///|
pub fn MockDriver::new(spec? : @spec.DialectSpec) -> MockDriver {
  {
    rows: [],
    next_id: 0,
    savepoints: [],
    named_savepoints: [],
    closed: false,
    custom_spec: spec,
  }
}

///|
fn MockDriver::run_savepoint(self : MockDriver, sql : String) -> Unit {
  let trimmed = sql.trim_start()
  let head = trimmed.to_upper()
  if head.has_prefix("SAVEPOINT ") {
    let name = trimmed[10:].to_owned().trim().to_owned()
    self.named_savepoints.push((name, self.rows.length()))
  } else if head.has_prefix("SAVE TRANSACTION ") {
    let name = trimmed[17:].to_owned().trim().to_owned()
    self.named_savepoints.push((name, self.rows.length()))
  } else if head.has_prefix("RELEASE SAVEPOINT ") {
    let name = trimmed[18:].to_owned().trim().to_owned()
    let mut i = self.named_savepoints.length() - 1
    while i >= 0 {
      if self.named_savepoints[i].0 == name {
        self.named_savepoints.remove(i) |> ignore
        return
      }
      i -= 1
    }
  } else if head.has_prefix("ROLLBACK TO SAVEPOINT ") {
    let name = trimmed[22:].to_owned().trim().to_owned()
    self.restore_savepoint(name)
  } else if head.has_prefix("ROLLBACK TRANSACTION ") {
    let name = trimmed[21:].to_owned().trim().to_owned()
    self.restore_savepoint(name)
  }
}

///|
fn MockDriver::restore_savepoint(self : MockDriver, name : String) -> Unit {
  let mut i = self.named_savepoints.length() - 1
  while i >= 0 {
    if self.named_savepoints[i].0 == name {
      self.rows = self.rows[:self.named_savepoints[i].1].to_owned()
      return
    }
    i -= 1
  }
}

///|
fn is_savepoint_statement(sql : String) -> Bool {
  let head = sql.trim_start().to_upper()
  head.has_prefix("SAVEPOINT ") ||
  head.has_prefix("SAVE TRANSACTION ") ||
  head.has_prefix("RELEASE SAVEPOINT ") ||
  head.has_prefix("ROLLBACK TO SAVEPOINT ") ||
  head.has_prefix("ROLLBACK TRANSACTION ")
}

///|
pub fn MockDriver::row_count(self : MockDriver) -> Int32 {
  self.rows.length()
}

///|
pub fn MockDriver::is_closed(self : MockDriver) -> Bool {
  self.closed
}

///|
pub fn MockDriver::in_transaction(self : MockDriver) -> Bool {
  self.savepoints.length() > 0
}

///|
pub fn MockDriver::bulk_ingest(self : MockDriver) -> MockBulkIngest {
  MockBulkIngest::new(self)
}

///|
pub impl @spec.Driver for MockDriver with fn spec(self : MockDriver) -> @spec.DialectSpec {
  match self.custom_spec {
    Some(s) => s
    None => @spec.sqlite_spec
  }
}

///|
pub impl @spec.Driver for MockDriver with fn execute(
  self : MockDriver,
  sql : String,
  params : Array[@spec.Value],
) -> @spec.ExecResult raise @spec.DbError {
  if self.closed {
    raise @spec.Closed
  }
  if is_savepoint_statement(sql) {
    self.run_savepoint(sql)
    return { rows_affected: 0, last_insert_id: 0, }
  }
  let columns = []
  for i in 0..<params.length() {
    columns.push("c" + i.to_string())
  }
  self.rows.push({ columns, values: params, })
  self.next_id = self.next_id + 1
  { rows_affected: 1, last_insert_id: self.next_id, }
}

///|
pub impl @spec.Driver for MockDriver with fn query(
  self : MockDriver,
  _sql : String,
  _params : Array[@spec.Value],
) -> Array[@spec.Row] raise @spec.DbError {
  if self.closed {
    raise @spec.Closed
  }
  self.rows[:].to_owned()
}

///|
pub impl @spec.Driver for MockDriver with fn begin(self : MockDriver) -> Unit raise @spec.DbError {
  if self.closed {
    raise @spec.Closed
  }
  self.savepoints.push(self.rows.length())
}

///|
pub impl @spec.Driver for MockDriver with fn commit(self : MockDriver) -> Unit raise @spec.DbError {
  if self.closed {
    raise @spec.Closed
  }
  if self.savepoints.pop() is None {
    raise @spec.QueryError("no transaction to commit")
  }
}

///|
pub impl @spec.Driver for MockDriver with fn rollback(self : MockDriver) -> Unit raise @spec.DbError {
  if self.closed {
    raise @spec.Closed
  }
  match self.savepoints.pop() {
    Some(n) => self.rows = self.rows[:n].to_owned()
    None => raise @spec.QueryError("no transaction to roll back")
  }
}

///|
pub impl @spec.Driver for MockDriver with fn close(self : MockDriver) -> Unit {
  self.closed = true
}

///|
pub extend MockDriver with @spec.Driver::{
  execute,
  begin,
  begin_with,
  ping,
  close,
  query_stream,
  commit,
  query,
  rollback,
  prepare,
  dialect,
  spec,
  capabilities,
}

///|
/// Reference in-memory `BulkIngest` writing staged rows into a `MockDriver` on `finish`.
pub struct MockBulkIngest {
  driver : MockDriver
  staged : Array[Array[@spec.Value]]
  mut closed : Bool
}

///|
pub fn MockBulkIngest::new(driver : MockDriver) -> MockBulkIngest {
  { driver, staged: [], closed: false, }
}

///|
pub impl @spec.BulkIngest for MockBulkIngest with fn write_row(
  self : MockBulkIngest,
  row : Array[@spec.Value],
) -> Unit raise @spec.DbError {
  if self.closed || self.driver.closed {
    raise @spec.Closed
  }
  self.staged.push(row)
}

///|
pub impl @spec.BulkIngest for MockBulkIngest with fn finish(
  self : MockBulkIngest,
) -> @spec.ExecResult raise @spec.DbError {
  if self.closed || self.driver.closed {
    raise @spec.Closed
  }
  self.closed = true
  let mut affected = 0L
  let mut last_id = 0L
  for row in self.staged {
    let res = self.driver.execute("BULK INSERT", row)
    affected += res.rows_affected
    last_id = res.last_insert_id
  }
  self.staged.clear()
  { rows_affected: affected, last_insert_id: last_id, }
}

///|
pub impl @spec.BulkIngest for MockBulkIngest with fn abort(
  self : MockBulkIngest,
) -> Unit {
  self.closed = true
  self.staged.clear()
}

///|
pub extend MockBulkIngest with @spec.BulkIngest::{
  write_row,
  write_batch,
  write_columns,
  finish,
  abort,
}
