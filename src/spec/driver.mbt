// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Synchronous database driver contract.
pub(open) trait Driver {
  fn execute(Self, String, Array[Value]) -> ExecResult raise DbError
  fn query(Self, String, Array[Value]) -> Array[Row] raise DbError
  fn query_stream(Self, String, Array[Value]) -> &Cursor raise DbError = _
  fn begin(Self) -> Unit raise DbError
  fn begin_with(Self, TxOptions) -> Unit raise DbError = _
  fn commit(Self) -> Unit raise DbError
  fn rollback(Self) -> Unit raise DbError
  fn close(Self) -> Unit
  fn ping(Self) -> Bool = _
  fn prepare(Self, String) -> &Stmt raise DbError = _
  fn dialect(Self) -> Dialect = _
  fn spec(Self) -> DialectSpec = _
  fn capabilities(Self) -> Capabilities = _
}

///|
impl Driver with fn dialect(_self : Self) -> Dialect {
  Sqlite
}

///|
impl Driver with fn spec(self : Self) -> DialectSpec {
  self.dialect().spec()
}

///|
impl Driver with fn capabilities(self : Self) -> Capabilities {
  Capabilities::for_dialect(self.dialect())
}

///|
impl Driver with fn begin_with(self : Self, _opts : TxOptions) -> Unit raise DbError {
  self.begin()
}

///|
impl Driver with fn prepare(self : Self, sql : String) -> &Stmt raise DbError {
  BufferedStmt::new(self, sql)
}

///|
impl Driver with fn ping(self : Self) -> Bool {
  try {
    self.query("SELECT 1", []) |> ignore
    true
  } catch {
    _ => false
  }
}

///|
impl Driver with fn query_stream(
  self : Self,
  sql : String,
  params : Array[Value],
) -> &Cursor raise DbError {
  ArrayCursor::new(self.query(sql, params))
}
