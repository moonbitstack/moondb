// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Asynchronous database driver contract.
pub(open) trait AsyncDriver {
  async fn execute(Self, String, Array[Value]) -> ExecResult raise DbError
  async fn query(Self, String, Array[Value]) -> Array[Row] raise DbError
  async fn query_stream(Self, String, Array[Value]) -> &AsyncCursor raise DbError = _
  async fn begin(Self) -> Unit raise DbError
  async fn begin_with(Self, TxOptions) -> Unit raise DbError = _
  async fn commit(Self) -> Unit raise DbError
  async fn rollback(Self) -> Unit raise DbError
  async fn close(Self) -> Unit
  async fn ping(Self) -> Bool = _
  async fn prepare(Self, String) -> &AsyncStmt raise DbError = _
  fn dialect(Self) -> Dialect = _
  fn spec(Self) -> DialectSpec = _
  fn capabilities(Self) -> Capabilities = _
}

///|
impl AsyncDriver with fn dialect(_self : Self) -> Dialect {
  Sqlite
}

///|
impl AsyncDriver with fn spec(self : Self) -> DialectSpec {
  self.dialect().spec()
}

///|
impl AsyncDriver with fn capabilities(self : Self) -> Capabilities {
  Capabilities::for_dialect(self.dialect())
}

///|
impl AsyncDriver with fn begin_with(self : Self, _opts : TxOptions) -> Unit raise DbError {
  self.begin()
}

///|
impl AsyncDriver with fn prepare(self : Self, sql : String) -> &AsyncStmt raise DbError {
  BufferedAsyncStmt::new(self, sql)
}

///|
impl AsyncDriver with fn ping(self) {
  try {
    self.query("SELECT 1", []) |> ignore
    true
  } catch {
    _ => false
  }
}

///|
impl AsyncDriver with fn query_stream(self, sql, params) {
  AsyncArrayCursor::new(self.query(sql, params))
}
