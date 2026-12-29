// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Narrow query-only view of a `Driver` (cannot close the connection).
pub(open) trait QueryExecutor {
  fn execute(Self, String, Array[@spec.Value]) -> @spec.ExecResult raise @spec.DbError
  fn query(Self, String, Array[@spec.Value]) -> Array[@spec.Row] raise @spec.DbError
  fn query_stream(Self, String, Array[@spec.Value]) -> &@spec.Cursor raise @spec.DbError
  fn dialect(Self) -> @spec.Dialect
  fn spec(Self) -> @spec.DialectSpec = _
  fn capabilities(Self) -> @spec.Capabilities
}

///|
impl QueryExecutor with fn spec(self : Self) -> @spec.DialectSpec {
  self.dialect().spec()
}

///|
pub struct Executor[T] {
  inner : T
}

///|
pub fn[T] Executor::new(inner : T) -> Executor[T] {
  { inner, }
}

///|
pub fn[T] Executor::driver(self : Executor[T]) -> T {
  self.inner
}

///|
pub fn[T : @spec.Driver] Executor::execute(
  self : Executor[T],
  sql : String,
  params : Array[@spec.Value],
) -> @spec.ExecResult raise @spec.DbError {
  self.inner.execute(sql, params)
}

///|
pub fn[T : @spec.Driver] Executor::query(
  self : Executor[T],
  sql : String,
  params : Array[@spec.Value],
) -> Array[@spec.Row] raise @spec.DbError {
  self.inner.query(sql, params)
}

///|
pub fn[T : @spec.Driver] Executor::query_stream(
  self : Executor[T],
  sql : String,
  params : Array[@spec.Value],
) -> &@spec.Cursor raise @spec.DbError {
  self.inner.query_stream(sql, params)
}

///|
pub fn[T : @spec.Driver] Executor::dialect(self : Executor[T]) -> @spec.Dialect {
  self.inner.dialect()
}

///|
pub fn[T : @spec.Driver] Executor::spec(
  self : Executor[T],
) -> @spec.DialectSpec {
  self.inner.spec()
}

///|
pub fn[T : @spec.Driver] Executor::capabilities(
  self : Executor[T],
) -> @spec.Capabilities {
  self.inner.capabilities()
}

///|
pub impl[T : @spec.Driver] QueryExecutor for Executor[T] with fn execute(
  self,
  sql,
  params,
) raise @spec.DbError {
  self.inner.execute(sql, params)
}

///|
pub impl[T : @spec.Driver] QueryExecutor for Executor[T] with fn query(
  self,
  sql,
  params,
) raise @spec.DbError {
  self.inner.query(sql, params)
}

///|
pub impl[T : @spec.Driver] QueryExecutor for Executor[T] with fn query_stream(
  self,
  sql,
  params,
) raise @spec.DbError {
  self.inner.query_stream(sql, params)
}

///|
pub impl[T : @spec.Driver] QueryExecutor for Executor[T] with fn dialect(self) {
  self.inner.dialect()
}

///|
pub impl[T : @spec.Driver] QueryExecutor for Executor[T] with fn spec(self) {
  self.inner.spec()
}

///|
pub impl[T : @spec.Driver] QueryExecutor for Executor[T] with fn capabilities(
  self,
) {
  self.inner.capabilities()
}

///|
/// Asynchronous counterpart of `QueryExecutor`.
pub(open) trait AsyncQueryExecutor {
  async fn execute(Self, String, Array[@spec.Value]) -> @spec.ExecResult raise @spec.DbError
  async fn query(Self, String, Array[@spec.Value]) -> Array[@spec.Row] raise @spec.DbError
  async fn query_stream(Self, String, Array[@spec.Value]) -> &@spec.AsyncCursor raise @spec.DbError
  fn dialect(Self) -> @spec.Dialect
  fn spec(Self) -> @spec.DialectSpec = _
  fn capabilities(Self) -> @spec.Capabilities
}

///|
impl AsyncQueryExecutor with fn spec(self : Self) -> @spec.DialectSpec {
  self.dialect().spec()
}

///|
pub struct AsyncExecutor[T] {
  inner : T
}

///|
pub fn[T] AsyncExecutor::new(inner : T) -> AsyncExecutor[T] {
  { inner, }
}

///|
pub fn[T] AsyncExecutor::driver(self : AsyncExecutor[T]) -> T {
  self.inner
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncExecutor::execute(
  self : AsyncExecutor[T],
  sql : String,
  params : Array[@spec.Value],
) -> @spec.ExecResult raise @spec.DbError {
  self.inner.execute(sql, params)
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncExecutor::query(
  self : AsyncExecutor[T],
  sql : String,
  params : Array[@spec.Value],
) -> Array[@spec.Row] raise @spec.DbError {
  self.inner.query(sql, params)
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncExecutor::query_stream(
  self : AsyncExecutor[T],
  sql : String,
  params : Array[@spec.Value],
) -> &@spec.AsyncCursor raise @spec.DbError {
  self.inner.query_stream(sql, params)
}

///|
pub fn[T : @spec.AsyncDriver] AsyncExecutor::dialect(
  self : AsyncExecutor[T],
) -> @spec.Dialect {
  self.inner.dialect()
}

///|
pub fn[T : @spec.AsyncDriver] AsyncExecutor::spec(
  self : AsyncExecutor[T],
) -> @spec.DialectSpec {
  self.inner.spec()
}

///|
pub fn[T : @spec.AsyncDriver] AsyncExecutor::capabilities(
  self : AsyncExecutor[T],
) -> @spec.Capabilities {
  self.inner.capabilities()
}

///|
pub impl[T : @spec.AsyncDriver] AsyncQueryExecutor for AsyncExecutor[T] with fn execute(
  self,
  sql,
  params,
) raise @spec.DbError {
  self.inner.execute(sql, params)
}

///|
pub impl[T : @spec.AsyncDriver] AsyncQueryExecutor for AsyncExecutor[T] with fn query(
  self,
  sql,
  params,
) raise @spec.DbError {
  self.inner.query(sql, params)
}

///|
pub impl[T : @spec.AsyncDriver] AsyncQueryExecutor for AsyncExecutor[T] with fn query_stream(
  self,
  sql,
  params,
) raise @spec.DbError {
  self.inner.query_stream(sql, params)
}

///|
pub impl[T : @spec.AsyncDriver] AsyncQueryExecutor for AsyncExecutor[T] with fn dialect(
  self,
) {
  self.inner.dialect()
}

///|
pub impl[T : @spec.AsyncDriver] AsyncQueryExecutor for AsyncExecutor[T] with fn spec(
  self,
) {
  self.inner.spec()
}

///|
pub impl[T : @spec.AsyncDriver] AsyncQueryExecutor for AsyncExecutor[T] with fn capabilities(
  self,
) {
  self.inner.capabilities()
}
