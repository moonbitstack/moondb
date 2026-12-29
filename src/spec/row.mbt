// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One row of a result set: column names aligned index-for-index with values.
#derive(Eq, Debug)
pub(all) struct Row {
  columns : Array[String]
  values : Array[Value]
}

///|
pub extend Row with Eq::{equal, not_equal}

///|
pub extend Row with Debug::{to_repr}

///|
/// The number of columns in the row.
pub fn Row::width(self : Row) -> Int32 {
  self.values.length()
}

///|
/// Iterate over the row's cell values in projection order.
pub fn Row::iter(self : Row) -> Iter[Value] {
  self.values.iter()
}

///|
/// Iterate over `(column_name, value)` pairs in projection order.
pub fn Row::iter2(self : Row) -> Iter2[String, Value] {
  let n = if self.columns.length() < self.values.length() {
    self.columns.length()
  } else {
    self.values.length()
  }
  let mut i = 0
  Iter2(
    Iter(fn() {
      if i < n {
        let pair = (self.columns[i], self.values[i])
        i += 1
        Some(pair)
      } else {
        None
      }
    }),
  )
}

///|
/// Subscript alias for `Row::get` (`row[idx]`). Raises `QueryError` if out of range.
#alias("_[_]")
pub fn Row::at(self : Row, idx : Int32) -> Value raise DbError {
  self.get(idx)
}

///|
/// The raw `Value` at column `idx` (0-based). Raises `QueryError` if out of range.
#callsite(autofill(loc))
pub fn Row::get(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Value raise DbError {
  if idx < 0 || idx >= self.values.length() {
    raise QueryError(
      "column index " +
      idx.to_string() +
      " out of range (row has " +
      self.values.length().to_string() +
      " columns) at " +
      loc.to_string(),
    )
  }
  self.values[idx]
}

///|
/// The `Value` of the column named `name`, or `None` if absent.
pub fn Row::by_name(self : Row, name : String) -> Value? {
  for i in 0..<self.columns.length() {
    if self.columns[i] == name {
      return Some(self.values[i])
    }
  }
  None
}

///|
/// Resolve a column `name` to its index, raising `QueryError` if absent.
#callsite(autofill(loc))
pub fn Row::index_of(
  self : Row,
  name : String,
  loc~ : SourceLoc,
) -> Int32 raise DbError {
  for i in 0..<self.columns.length() {
    if self.columns[i] == name {
      return i
    }
  }
  raise QueryError("no such column: " + name + " at " + loc.to_string())
}

///|
/// Whether column `idx` is SQL `NULL`.
#callsite(autofill(loc))
pub fn Row::is_null(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Bool raise DbError {
  self.get(idx, loc~).is_null()
}

///|
/// Whether the column named `name` is SQL `NULL`.
#callsite(autofill(loc))
pub fn Row::is_null_by(
  self : Row,
  name : String,
  loc~ : SourceLoc,
) -> Bool raise DbError {
  self.get(self.index_of(name, loc~), loc~).is_null()
}

///|
/// Read column `idx` as any `FromValue` type.
#callsite(autofill(loc))
pub fn[T : FromValue] Row::read(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> T raise DbError {
  let v = self.get(idx, loc~)
  T::from_value(v) catch {
    TypeError(m) =>
      raise TypeError(
        "column " + idx.to_string() + " is " + m + " at " + loc.to_string(),
      )
    e => raise e
  }
}

///|
#callsite(autofill(loc))
pub fn Row::bool(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Bool raise DbError {
  self.read(idx, loc~)
}

///|
#callsite(autofill(loc))
pub fn Row::int(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Int32 raise DbError {
  self.read(idx, loc~)
}

///|
#callsite(autofill(loc))
pub fn Row::int64(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Int64 raise DbError {
  self.read(idx, loc~)
}

///|
#callsite(autofill(loc))
pub fn Row::float(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Float raise DbError {
  self.read(idx, loc~)
}

///|
#callsite(autofill(loc))
pub fn Row::double(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Double raise DbError {
  self.read(idx, loc~)
}

///|
#callsite(autofill(loc))
pub fn Row::text(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> String raise DbError {
  self.read(idx, loc~)
}

///|
#callsite(autofill(loc))
pub fn Row::blob(
  self : Row,
  idx : Int32,
  loc~ : SourceLoc,
) -> Bytes raise DbError {
  self.read(idx, loc~)
}

///|
pub fn Row::time(self : Row, idx : Int32) -> String raise DbError {
  match self.get(idx) {
    Time(s) => s
    other =>
      raise TypeError(
        "column " + idx.to_string() + " is " + other.kind() + ", not Time",
      )
  }
}

///|
pub fn Row::numeric(self : Row, idx : Int32) -> String raise DbError {
  match self.get(idx) {
    Numeric(s) => s
    other =>
      raise TypeError(
        "column " + idx.to_string() + " is " + other.kind() + ", not Numeric",
      )
  }
}

///|
pub fn Row::uuid(self : Row, idx : Int32) -> Bytes raise DbError {
  match self.get(idx) {
    Uuid(b) => b
    other =>
      raise TypeError(
        "column " + idx.to_string() + " is " + other.kind() + ", not Uuid",
      )
  }
}

///|
pub fn Row::json(self : Row, idx : Int32) -> String raise DbError {
  match self.get(idx) {
    Json(s) => s
    other =>
      raise TypeError(
        "column " + idx.to_string() + " is " + other.kind() + ", not Json",
      )
  }
}

///|
pub fn Row::array(self : Row, idx : Int32) -> Array[Value] raise DbError {
  match self.get(idx) {
    Array(items) => items
    other =>
      raise TypeError(
        "column " + idx.to_string() + " is " + other.kind() + ", not Array",
      )
  }
}

///|
pub fn Row::vector(self : Row, idx : Int32) -> FixedArray[Float] raise DbError {
  match self.get(idx) {
    Vector(xs) => xs
    other =>
      raise TypeError(
        "column " + idx.to_string() + " is " + other.kind() + ", not Vector",
      )
  }
}

///|
#callsite(autofill(loc))
pub fn[T : FromValue] Row::read_by(
  self : Row,
  name : String,
  loc~ : SourceLoc,
) -> T raise DbError {
  self.read(self.index_of(name, loc~), loc~)
}

///|
pub fn Row::bool_by(self : Row, name : String) -> Bool raise DbError {
  self.bool(self.index_of(name))
}

///|
pub fn Row::int_by(self : Row, name : String) -> Int32 raise DbError {
  self.int(self.index_of(name))
}

///|
pub fn Row::int64_by(self : Row, name : String) -> Int64 raise DbError {
  self.int64(self.index_of(name))
}

///|
pub fn Row::float_by(self : Row, name : String) -> Float raise DbError {
  self.float(self.index_of(name))
}

///|
pub fn Row::double_by(self : Row, name : String) -> Double raise DbError {
  self.double(self.index_of(name))
}

///|
pub fn Row::text_by(self : Row, name : String) -> String raise DbError {
  self.text(self.index_of(name))
}

///|
pub fn Row::blob_by(self : Row, name : String) -> Bytes raise DbError {
  self.blob(self.index_of(name))
}

///|
pub fn Row::time_by(self : Row, name : String) -> String raise DbError {
  self.time(self.index_of(name))
}

///|
pub fn Row::numeric_by(self : Row, name : String) -> String raise DbError {
  self.numeric(self.index_of(name))
}

///|
pub fn Row::uuid_by(self : Row, name : String) -> Bytes raise DbError {
  self.uuid(self.index_of(name))
}

///|
pub fn Row::json_by(self : Row, name : String) -> String raise DbError {
  self.json(self.index_of(name))
}

///|
pub fn Row::array_by(self : Row, name : String) -> Array[Value] raise DbError {
  self.array(self.index_of(name))
}

///|
pub fn Row::vector_by(
  self : Row,
  name : String,
) -> FixedArray[Float] raise DbError {
  self.vector(self.index_of(name))
}

///|
/// Outcome of a non-query statement (INSERT/UPDATE/DELETE/DDL).
#derive(Eq)
pub(all) struct ExecResult {
  rows_affected : Int64
  last_insert_id : Int64
}

///|
pub extend ExecResult with Eq::{not_equal, equal}
