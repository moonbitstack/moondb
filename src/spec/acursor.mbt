// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Asynchronous forward-only cursor over a query's rows.
pub(open) trait AsyncCursor {
  async fn next(Self) -> Row? raise DbError
  async fn close(Self) -> Unit
  fn columns(Self) -> Array[String] = _
  async fn fetch_many(Self, Int32) -> Array[Row] raise DbError = _
}

///|
impl AsyncCursor with fn columns(_self : Self) -> Array[String] {
  []
}

///|
impl AsyncCursor with fn fetch_many(self : Self, max_rows : Int32) -> Array[Row] raise DbError {
  if max_rows <= 0 {
    return []
  }
  let out : Array[Row] = []
  for _ in 0..<max_rows {
    match self.next() {
      Some(row) => out.push(row)
      None => break
    }
  }
  out
}

///|
/// An `AsyncCursor` over already-materialised rows.
pub struct AsyncArrayCursor {
  rows : Array[Row]
  mut pos : Int32
}

///|
pub fn AsyncArrayCursor::new(rows : Array[Row]) -> AsyncArrayCursor {
  { rows, pos: 0, }
}

///|
pub impl AsyncCursor for AsyncArrayCursor with fn next(self : AsyncArrayCursor) -> Row? raise DbError {
  if self.pos < self.rows.length() {
    let row = self.rows[self.pos]
    self.pos += 1
    Some(row)
  } else {
    None
  }
}

///|
pub impl AsyncCursor for AsyncArrayCursor with fn close(self : AsyncArrayCursor) -> Unit {
  self.pos = self.rows.length()
}

///|
pub impl AsyncCursor for AsyncArrayCursor with fn columns(
  self : AsyncArrayCursor,
) -> Array[String] {
  if self.rows.is_empty() {
    []
  } else {
    self.rows[0].columns
  }
}

///|
/// Drain an async cursor into an array.
pub async fn drain_async(cursor : &AsyncCursor) -> Array[Row] raise DbError {
  let out = []
  for row = cursor.next(); row is Some(r); row = cursor.next() {
    out.push(r)
  }
  out
}

///|
/// Zero-copy columnar `Apache Arrow` IPC stream contract for OLAP backends.
pub(open) trait AsyncArrowSource {
  async fn query_arrow_ipc(Self, String, Array[Value]) -> Array[BytesView] raise DbError
}

///|
pub extend AsyncArrayCursor with AsyncCursor::{close, next, columns, fetch_many}
