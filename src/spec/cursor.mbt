// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Prefetch and backpressure watermarks for streaming cursors.
#derive(Eq, Debug)
pub(all) struct CursorConfig {
  fetch_size : Int32
  low_watermark : Int32
  high_watermark : Int32
}

///|
pub extend CursorConfig with Eq::{equal, not_equal}

///|
pub extend CursorConfig with Debug::{to_repr}

///|
pub fn CursorConfig::new(
  fetch_size~ : Int32 = 256,
  low_watermark~ : Int32 = 64,
  high_watermark~ : Int32 = 256,
) -> CursorConfig raise DbError {
  if fetch_size <= 0 {
    raise QueryError("cursor fetch_size must be positive")
  }
  if low_watermark <= 0 || low_watermark > high_watermark {
    raise QueryError("cursor watermarks must satisfy 0 < low <= high")
  }
  { fetch_size, low_watermark, high_watermark, }
}

///|
/// Forward-only cursor over a query's rows.
pub(open) trait Cursor {
  fn next(Self) -> Row? raise DbError
  fn close(Self) -> Unit
  fn columns(Self) -> Array[String] = _
  fn fetch_many(Self, Int32) -> Array[Row] raise DbError = _
}

///|
impl Cursor with fn columns(_self : Self) -> Array[String] {
  []
}

///|
impl Cursor with fn fetch_many(self : Self, max_rows : Int32) -> Array[Row] raise DbError {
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
/// A `Cursor` over an already-materialised `Array[Row]`.
pub struct ArrayCursor {
  rows : Array[Row]
  mut pos : Int32
}

///|
pub fn ArrayCursor::new(rows : Array[Row]) -> ArrayCursor {
  { rows, pos: 0, }
}

///|
pub impl Cursor for ArrayCursor with fn next(self : ArrayCursor) -> Row? raise DbError {
  if self.pos < self.rows.length() {
    let row = self.rows[self.pos]
    self.pos += 1
    Some(row)
  } else {
    None
  }
}

///|
pub impl Cursor for ArrayCursor with fn close(self : ArrayCursor) -> Unit {
  self.pos = self.rows.length()
}

///|
pub impl Cursor for ArrayCursor with fn columns(self : ArrayCursor) -> Array[
  String,
] {
  if self.rows.is_empty() {
    []
  } else {
    self.rows[0].columns
  }
}

///|
/// Drain a cursor into an array.
pub fn drain(cursor : &Cursor) -> Array[Row] raise DbError {
  let out = []
  for row = cursor.next(); row is Some(r); row = cursor.next() {
    out.push(r)
  }
  out
}

///|
/// Wrap a `Cursor` as an `Iter[Row]`, closing it on exhaustion.
pub fn cursor_iter(cursor : &Cursor) -> Iter[Row] {
  Iter(fn() {
    let next_row = cursor.next() catch {
      _ => {
        cursor.close()
        return None
      }
    }
    if next_row is None {
      cursor.close()
    }
    next_row
  })
}

///|
pub extend ArrayCursor with Cursor::{close, next, columns, fetch_many}
