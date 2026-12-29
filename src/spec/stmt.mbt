// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A statement prepared once and executed repeatedly with new bound values.
pub(open) trait Stmt {
  fn bind(Self, Array[Value]) -> Unit raise DbError
  fn execute(Self) -> ExecResult raise DbError
  fn query(Self) -> Array[Row] raise DbError
  fn query_stream(Self) -> &Cursor raise DbError = _
  fn close(Self) -> Unit
  fn sql(Self) -> String
  fn params(Self) -> Array[String]
  fn bind_named(Self, Map[String, Value]) -> Unit raise DbError = _
}

///|
impl Stmt with fn bind_named(self : Self, args : Map[String, Value]) raise DbError {
  let names = self.params()
  if names.is_empty() {
    raise TypeError("statement has no named parameters")
  }
  let out : Array[Value] = []
  for name in names {
    match args.get(name) {
      Some(v) => out.push(v)
      None => raise TypeError("missing parameter :" + name)
    }
  }
  for name in args.keys() {
    if !names.contains(name) {
      raise TypeError("unexpected parameter :" + name)
    }
  }
  self.bind(out)
}

///|
impl AsyncStmt with fn bind_named(self : Self, args : Map[String, Value]) raise DbError {
  let names = self.params()
  if names.is_empty() {
    raise TypeError("statement has no named parameters")
  }
  let out : Array[Value] = []
  for name in names {
    match args.get(name) {
      Some(v) => out.push(v)
      None => raise TypeError("missing parameter :" + name)
    }
  }
  for name in args.keys() {
    if !names.contains(name) {
      raise TypeError("unexpected parameter :" + name)
    }
  }
  self.bind(out)
}

///|
impl Stmt with fn query_stream(self : Self) -> &Cursor raise DbError {
  ArrayCursor::new(self.query())
}

///|
/// Asynchronous counterpart of `Stmt`.
pub(open) trait AsyncStmt {
  async fn bind(Self, Array[Value]) -> Unit raise DbError
  async fn execute(Self) -> ExecResult raise DbError
  async fn query(Self) -> Array[Row] raise DbError
  async fn query_stream(Self) -> &AsyncCursor raise DbError = _
  async fn close(Self) -> Unit
  fn sql(Self) -> String
  fn params(Self) -> Array[String]
  async fn bind_named(Self, Map[String, Value]) -> Unit raise DbError = _
}

///|
impl AsyncStmt with fn query_stream(self : Self) -> &AsyncCursor raise DbError {
  AsyncArrayCursor::new(self.query())
}

///|
/// Default client-side `Stmt` fallback when a driver lacks server preparation.
pub struct BufferedStmt[T] {
  driver : T
  text : String
  mut params : Array[Value]
  mut closed : Bool
}

///|
pub fn[T] BufferedStmt::new(driver : T, sql : String) -> BufferedStmt[T] {
  { driver, text: sql, params: [], closed: false, }
}

///|
fn[T] BufferedStmt::ensure_open(self : BufferedStmt[T]) -> Unit raise DbError {
  if self.closed {
    raise Closed
  }
}

///|
impl[T : Driver] Stmt for BufferedStmt[T] with fn bind(self, params) raise DbError {
  self.ensure_open()
  self.params = params
}

///|
impl[T : Driver] Stmt for BufferedStmt[T] with fn execute(self) raise DbError {
  self.ensure_open()
  self.driver.execute(self.text, self.params)
}

///|
impl[T : Driver] Stmt for BufferedStmt[T] with fn query(self) raise DbError {
  self.ensure_open()
  self.driver.query(self.text, self.params)
}

///|
impl[T : Driver] Stmt for BufferedStmt[T] with fn query_stream(self) raise DbError {
  self.ensure_open()
  self.driver.query_stream(self.text, self.params)
}

///|
impl[T : Driver] Stmt for BufferedStmt[T] with fn close(self) {
  self.closed = true
}

///|
impl[T : Driver] Stmt for BufferedStmt[T] with fn sql(self) {
  self.text
}

///|
impl[T : Driver] Stmt for BufferedStmt[T] with fn params(_self) {
  []
}

///|
/// Default client-side `AsyncStmt` fallback.
pub struct BufferedAsyncStmt[T] {
  driver : T
  text : String
  mut params : Array[Value]
  mut closed : Bool
}

///|
pub fn[T] BufferedAsyncStmt::new(
  driver : T,
  sql : String,
) -> BufferedAsyncStmt[T] {
  { driver, text: sql, params: [], closed: false, }
}

///|
fn[T] BufferedAsyncStmt::ensure_open(
  self : BufferedAsyncStmt[T],
) -> Unit raise DbError {
  if self.closed {
    raise Closed
  }
}

///|
impl[T : AsyncDriver] AsyncStmt for BufferedAsyncStmt[T] with fn bind(
  self,
  params,
) raise DbError {
  self.ensure_open()
  self.params = params
}

///|
impl[T : AsyncDriver] AsyncStmt for BufferedAsyncStmt[T] with fn execute(self) raise DbError {
  self.ensure_open()
  self.driver.execute(self.text, self.params)
}

///|
impl[T : AsyncDriver] AsyncStmt for BufferedAsyncStmt[T] with fn query(self) raise DbError {
  self.ensure_open()
  self.driver.query(self.text, self.params)
}

///|
impl[T : AsyncDriver] AsyncStmt for BufferedAsyncStmt[T] with fn query_stream(
  self,
) raise DbError {
  self.ensure_open()
  self.driver.query_stream(self.text, self.params)
}

///|
impl[T : AsyncDriver] AsyncStmt for BufferedAsyncStmt[T] with fn close(self) {
  self.closed = true
}

///|
impl[T : AsyncDriver] AsyncStmt for BufferedAsyncStmt[T] with fn sql(self) {
  self.text
}

///|
impl[T : AsyncDriver] AsyncStmt for BufferedAsyncStmt[T] with fn params(_self) {
  []
}
