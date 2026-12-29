// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// `RowBinaryWithNamesAndTypes`: the column count and two header rows of names and
// type strings, then one binary row after another with no row count. It is the format
// to read when a value must survive exactly — no text rendering, no JSON number
// precision, no per-row parsing — and it is what this driver always asks for.

///|
/// A read position over one response body.
priv struct Cursor {
  data : Bytes
  mut at : Int32
}

///|
fn Cursor::new(data : Bytes) -> Cursor {
  { data, at: 0, }
}

///|
fn Cursor::done(self : Cursor) -> Bool {
  self.at >= self.data.length()
}

///|
/// One unsigned byte.
fn Cursor::u8(self : Cursor) -> Int32 raise @moondb.DbError {
  self.need(1)
  let byte = self.data[self.at].to_int()
  self.at += 1
  byte
}

///|
/// `width` bytes, little-endian, as an integer in `Int64`.
fn Cursor::le(self : Cursor, width : Int32) -> Int64 raise @moondb.DbError {
  self.need(width)
  let mut value = 0L
  let mut shift = 0
  for i = 0; i < width; i = i + 1 {
    value = value | (self.data[self.at + i].to_int64() << shift)
    shift += 8
  }
  self.at += width
  value
}

///|
/// Sign-extend a little-endian integer of `width` bytes (1, 2, 4, or 8).
fn Cursor::sle(self : Cursor, width : Int32) -> Int64 raise @moondb.DbError {
  let raw = self.le(width)
  if width >= 8 {
    raw
  } else {
    let shift = 64 - width * 8
    raw << shift >> shift
  }
}

///|
/// `16` bytes little-endian as `(low_u64, high_u64)`.
fn Cursor::i128_le(self : Cursor) -> (UInt64, UInt64) raise @moondb.DbError {
  let lo = self.le(8).reinterpret_as_uint64()
  let hi = self.le(8).reinterpret_as_uint64()
  (lo, hi)
}

///|
/// `n` bytes verbatim.
fn Cursor::take(self : Cursor, n : Int32) -> Bytes raise @moondb.DbError {
  self.need(n)
  let out = self.data[self.at:self.at + n].to_owned()
  self.at += n
  out
}

///|
/// An unsigned LEB128 integer, which is how the format spells every length.
fn Cursor::varint(self : Cursor) -> Int64 raise @moondb.DbError {
  let mut value = 0L
  let mut shift = 0
  for ;; {
    let byte = self.u8()
    value = value | ((byte & 0x7F).to_int64() << shift)
    if (byte & 0x80) == 0 {
      return value
    }
    shift += 7
    if shift > 63 {
      raise @moondb.DbError::QueryError("protocol: varint longer than 64 bits")
    }
  }
  value
}

///|
fn Cursor::need(self : Cursor, n : Int32) -> Unit raise @moondb.DbError {
  if n < 0 || self.at + n > self.data.length() {
    raise @moondb.DbError::QueryError(
      "protocol: result ended " +
      n.to_string() +
      " bytes early at offset " +
      self.at.to_string(),
    )
  }
}

///|
/// A length-prefixed byte string.
fn Cursor::string(self : Cursor) -> String raise @moondb.DbError {
  let len = self.varint().to_int()
  let raw = self.take(len)
  @utf8.decode(raw) catch {
    _ =>
      raise @moondb.DbError::QueryError(
        "protocol: column name or type is not UTF-8",
      )
  }
}

///|
/// Decode a whole `RowBinaryWithNamesAndTypes` body.
fn decode_table(body : Bytes) -> Array[@moondb.Row] raise @moondb.DbError {
  let cursor = Cursor::new(body)
  let n = cursor.varint().to_int()
  if n < 0 || n > 65536 {
    raise @moondb.DbError::QueryError(
      "protocol: implausible column count " + n.to_string(),
    )
  }
  let names = []
  for step = 0; step < n; step = step + 1 {
    names.push(cursor.string())
  }
  let types = []
  for step = 0; step < n; step = step + 1 {
    types.push(cursor.string())
  }
  let rows : Array[@moondb.Row] = []
  for ;; {
    if cursor.done() {
      break
    }
    let values : Array[@moondb.Value] = []
    for i = 0; i < n; i = i + 1 {
      values.push(decode_value(cursor, types[i]))
    }
    rows.push({ columns: names, values, })
  }
  rows
}

///|
/// Read a little-endian `Float32` cell from `cursor`.
fn read_f32_le(cursor : Cursor) -> Float raise @moondb.DbError {
  let raw = reversed(cursor.take(4))
  match @fixed.read_f32(raw[:]) {
    Some(value) => value
    None => raise @moondb.DbError::QueryError("protocol: short Float32 cell")
  }
}

///|
/// Read a little-endian `Float64` cell from `cursor`.
fn read_f64_le(cursor : Cursor) -> Double raise @moondb.DbError {
  let raw = reversed(cursor.take(8))
  match @fixed.read_f64(raw[:]) {
    Some(value) => value
    None => raise @moondb.DbError::QueryError("protocol: short Float64 cell")
  }
}

///|
/// Decode one value of `type` at the cursor.
fn decode_value(
  cursor : Cursor,
  type_ : String,
) -> @moondb.Value raise @moondb.DbError {
  if type_ == "Bool" {
    return @moondb.Value::Bool(cursor.u8() != 0)
  }
  if type_ == "String" {
    let len = cursor.varint().to_int()
    return blob_or_text(cursor.take(len))
  }
  if type_ == "Nothing" {
    return @moondb.Value::Null
  }
  // In RowBinary, LowCardinality(T) serializes values identically to T.
  if type_.has_prefix("LowCardinality(") {
    return decode_value(cursor, between(type_, "LowCardinality("))
  }
  if type_.has_prefix("Nullable(") {
    let inner = between(type_, "Nullable(")
    if cursor.u8() != 0 {
      return @moondb.Value::Null
    }
    return decode_value(cursor, inner)
  }
  if type_.has_prefix("Array(") {
    let inner = between(type_, "Array(")
    let len = cursor.varint().to_int()
    if inner == "Float32" {
      let xs : FixedArray[Float] = FixedArray::make(len, 0.0)
      for i = 0; i < len; i = i + 1 {
        xs[i] = read_f32_le(cursor)
      }
      return @moondb.Value::Vector(xs)
    }
    let items = []
    for step = 0; step < len; step = step + 1 {
      items.push(decode_value(cursor, inner))
    }
    return @moondb.Value::Array(items)
  }
  if type_.has_prefix("FixedString(") {
    let width = parse_int(between(type_, "FixedString("), 0)
    return blob_or_text(cursor.take(width))
  }
  if type_.has_prefix("Enum8(") {
    return @moondb.Value::Int(cursor.sle(1).to_int())
  }
  if type_.has_prefix("Enum16(") {
    return @moondb.Value::Int(cursor.sle(2).to_int())
  }
  if type_ == "IPv4" {
    return @moondb.Value::Text(ipv4_text(cursor.le(4).to_int()))
  }
  if type_ == "IPv6" {
    return @moondb.Value::Text(ipv6_text(cursor.take(16)))
  }
  if type_ == "UUID" {
    return @moondb.Value::Uuid(uuid_bytes(cursor.take(16)))
  }
  if type_ == "Date" {
    return @moondb.Value::Time(civil_date(cursor.le(2).to_int()))
  }
  if type_ == "Date32" {
    return @moondb.Value::Time(civil_date(cursor.sle(4).to_int()))
  }
  if type_.has_prefix("DateTime64(") {
    let scale = parse_int(first_arg(type_), 3)
    let ticks = cursor.le(8)
    return @moondb.Value::Time(datetime_text(ticks, scale))
  }
  if type_.has_prefix("DateTime(") || type_ == "DateTime" {
    return @moondb.Value::Time(datetime_text(cursor.le(4), 0))
  }
  if type_.has_prefix("Decimal32(") {
    let scale = parse_int(first_arg(type_), 0)
    return @moondb.Value::Numeric(decimal_text(cursor.sle(4), scale))
  }
  if type_.has_prefix("Decimal64(") {
    let scale = parse_int(first_arg(type_), 0)
    return @moondb.Value::Numeric(decimal_text(cursor.sle(8), scale))
  }
  if type_.has_prefix("Decimal128(") {
    let scale = parse_int(first_arg(type_), 0)
    let (lo, hi) = cursor.i128_le()
    return @moondb.Value::Numeric(decimal128_text(lo, hi, scale))
  }
  if type_.has_prefix("Decimal(") {
    let scale = parse_int(last_arg(type_), 0)
    let width = decimal_width(first_arg(type_))
    if width == 16 {
      let (lo, hi) = cursor.i128_le()
      return @moondb.Value::Numeric(decimal128_text(lo, hi, scale))
    }
    if width <= 8 {
      return @moondb.Value::Numeric(decimal_text(cursor.sle(width), scale))
    }
    raise @moondb.DbError::QueryError(
      "unsupported decimal width for \"" + type_ + "\"",
    )
  }
  match type_ {
    "Int8" => @moondb.Value::Int(cursor.sle(1).to_int())
    "Int16" => @moondb.Value::Int(cursor.sle(2).to_int())
    "Int32" => @moondb.Value::Int(cursor.sle(4).to_int())
    "Int64" => @moondb.Value::Int64(cursor.le(8))
    "UInt8" => @moondb.Value::Int(cursor.le(1).to_int())
    "UInt16" => @moondb.Value::Int(cursor.le(2).to_int())
    "UInt32" => @moondb.Value::Int64(cursor.le(4))
    "UInt64" => @moondb.Value::Int64(cursor.le(8))
    "Float32" => @moondb.Value::Double(read_f32_le(cursor).to_double())
    "Float64" => @moondb.Value::Double(read_f64_le(cursor))
    other =>
      raise @moondb.DbError::QueryError(
        "unsupported column type \"" +
        other +
        "\": the driver decodes RowBinary for integers, floats, strings, " +
        "fixed strings, bools, dates, datetimes, decimals (up to 128-bit), " +
        "UUIDs, IPv4/IPv6, enums, LowCardinality, arrays, Float32 vectors " +
        "and their nullable forms",
      )
  }
}
