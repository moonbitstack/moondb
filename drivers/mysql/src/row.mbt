// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Binary-protocol result-row decoder and packed IEEE 754 little-endian f32
// vector codec (MySQL 9.0 VECTOR wire format).

///|
/// Encode a fixed-length `Float` vector as packed little-endian IEEE 754 bytes.
pub fn encode_vector_bytes(xs : FixedArray[Float]) -> Bytes {
  let buf = Buffer(capacity=xs.length() * 4)
  for x in xs {
    let bits = x.reinterpret_as_uint()
    put_uint_le(buf, bits.to_int64(), 4)
  }
  buf.to_bytes()
}

///|
/// Decode packed little-endian IEEE 754 `f32` bytes into `@moondb.Value::Vector`.
pub fn decode_vector_bytes(bytes : Bytes) -> @moondb.Value raise MysqlError {
  if bytes.length() % 4 != 0 {
    raise ProtocolError(
      "malformed VECTOR payload length: " + bytes.length().to_string(),
    )
  }
  let n = bytes.length() / 4
  let out : FixedArray[Float] = FixedArray::make(n, Float::from_int(0))
  for i in 0..<n {
    let off = i * 4
    match @fixed.read_f32(bytes[off:off + 4], order=@fixed.Little) {
      Some(f) => out[i] = f
      None => raise ProtocolError("short vector float element")
    }
  }
  @moondb.Value::Vector(out)
}

///|
/// Decode one binary-protocol result row against `columns` into a [`@moondb.Row`].
/// The row header is `0x00`, then a NULL bitmap offset by two bits, then each
/// non-NULL value in the column's binary type.
pub fn decode_binary_row(
  payload : Bytes,
  columns : Array[ColumnDef],
) -> @moondb.Row raise MysqlError {
  let r = PacketReader::new(payload)
  guard r.u8() == 0x00 else {
    raise ProtocolError("expected binary row header")
  }
  let n = columns.length()
  let bitmap = r.bytes((n + 7 + 2) / 8)
  let values : Array[@moondb.Value] = []
  for i in 0..<n {
    let is_null = ((bitmap[(i + 2) / 8].to_int() >> ((i + 2) % 8)) & 1) == 1
    if is_null {
      values.push(@moondb.Value::Null)
    } else {
      values.push(decode_binary_value(r, columns[i]))
    }
  }
  @moondb.Row::{ columns: columns.map(fn(c) { c.name }), values, }
}

///|
fn decode_binary_value(
  r : PacketReader,
  col : ColumnDef,
) -> @moondb.Value raise MysqlError {
  let t = col.column_type
  let unsigned = (col.flags & UNSIGNED_FLAG) != 0
  if t == MYSQL_TYPE_TINY {
    read_int(r.bytes(1), 1, unsigned)
  } else if t == MYSQL_TYPE_SHORT || t == MYSQL_TYPE_YEAR {
    read_int(r.bytes(2), 2, unsigned)
  } else if t == MYSQL_TYPE_LONG || t == MYSQL_TYPE_INT24 {
    read_int(r.bytes(4), 4, unsigned)
  } else if t == MYSQL_TYPE_LONGLONG {
    read_bigint(r.bytes(8), unsigned)
  } else if t == MYSQL_TYPE_FLOAT {
    let b = r.bytes(4)
    match @fixed.read_f32(b[:], order=@fixed.Little) {
      Some(f) => @moondb.Value::Double(f.to_double())
      None => raise ProtocolError("short float")
    }
  } else if t == MYSQL_TYPE_DOUBLE {
    let b = r.bytes(8)
    match @fixed.read_f64(b[:], order=@fixed.Little) {
      Some(d) => @moondb.Value::Double(d)
      None => raise ProtocolError("short double")
    }
  } else if t == MYSQL_TYPE_DECIMAL || t == MYSQL_TYPE_NEWDECIMAL {
    @moondb.Value::Numeric(bytes_to_string(lenenc_or_empty(r)))
  } else if t == MYSQL_TYPE_DATE ||
    t == MYSQL_TYPE_DATETIME ||
    t == MYSQL_TYPE_TIMESTAMP {
    decode_binary_date(r, t)
  } else if t == MYSQL_TYPE_TIME {
    decode_binary_time(r)
  } else if t == MYSQL_TYPE_VECTOR {
    decode_vector_bytes(lenenc_or_empty(r))
  } else if t == MYSQL_TYPE_JSON {
    @moondb.Value::Json(bytes_to_string(lenenc_or_empty(r)))
  } else {
    let b = lenenc_or_empty(r)
    if col.charset == COLLATION_BINARY {
      @moondb.Value::Blob(b)
    } else {
      @moondb.Value::Text(bytes_to_string(b))
    }
  }
}

///|
fn lenenc_or_empty(r : PacketReader) -> Bytes raise MysqlError {
  match r.lenenc_bytes() {
    Some(b) => b
    None => b""
  }
}

///|
/// Decode a little-endian integer cell of `width` bytes. An unsigned value wider than
/// `Int32` is returned as `Int64` instead of being truncated.
fn read_int(b : Bytes, width : Int32, unsigned : Bool) -> @moondb.Value {
  let mut v : Int64 = 0L
  for i = 0; i < width; i = i + 1 {
    v = v | (b[i].to_int64() << (8 * i))
  }
  if !unsigned {
    let bits = width * 8
    let sign_bit = 1L << (bits - 1)
    if v >= sign_bit {
      v = v - (1L << bits)
    }
    return @moondb.Value::Int(v.to_int())
  }
  if v > 2147483647L {
    @moondb.Value::Int64(v)
  } else {
    @moondb.Value::Int(v.to_int())
  }
}

///|
fn read_bigint(b : Bytes, unsigned : Bool) -> @moondb.Value {
  let u = match @fixed.read_u64(b[:], order=@fixed.Little) {
    Some(u) => u
    None => return @moondb.Value::Null
  }
  if unsigned {
    if u.reinterpret_as_int64() < 0L {
      // Above 2^63-1 there is no signed 64-bit fit; keep the exact digits.
      @moondb.Value::Text(u.to_string())
    } else {
      @moondb.Value::Int64(u.reinterpret_as_int64())
    }
  } else {
    @moondb.Value::Int64(u.reinterpret_as_int64())
  }
}

///|
fn decode_binary_date(
  r : PacketReader,
  t : Int32,
) -> @moondb.Value raise MysqlError {
  let len = r.u8()
  if len == 0 {
    return @moondb.Value::Time("0000-00-00")
  }
  let b = r.bytes(len)
  let year = b[0].to_int() | (b[1].to_int() << 8)
  let month = b[2].to_int()
  let day = b[3].to_int()
  let date = pad4(year) + "-" + pad2(month) + "-" + pad2(day)
  if t == MYSQL_TYPE_DATE {
    return @moondb.Value::Time(date)
  }
  let mut hour = 0
  let mut minute = 0
  let mut second = 0
  let mut micros = 0
  if len >= 7 {
    hour = b[4].to_int()
    minute = b[5].to_int()
    second = b[6].to_int()
  }
  if len >= 11 {
    micros = b[7].to_int() |
      (b[8].to_int() << 8) |
      (b[9].to_int() << 16) |
      (b[10].to_int() << 24)
  }
  let sb = StringBuilder()
  sb.write_string(date)
  sb.write_char('T')
  sb.write_string(pad2(hour))
  sb.write_char(':')
  sb.write_string(pad2(minute))
  sb.write_char(':')
  sb.write_string(pad2(second))
  if micros != 0 {
    sb.write_char('.')
    sb.write_string(pad_left(micros.to_string(), 6))
  }
  @moondb.Value::Time(sb.to_string())
}

///|
fn decode_binary_time(r : PacketReader) -> @moondb.Value raise MysqlError {
  let len = r.u8()
  if len == 0 {
    return @moondb.Value::Time("00:00:00")
  }
  let b = r.bytes(len)
  let neg = b[0].to_int() != 0
  let days = b[1].to_int() |
    (b[2].to_int() << 8) |
    (b[3].to_int() << 16) |
    (b[4].to_int() << 24)
  let hour = b[5].to_int()
  let minute = b[6].to_int()
  let second = b[7].to_int()
  let mut micros = 0
  if len >= 12 {
    micros = b[8].to_int() |
      (b[9].to_int() << 8) |
      (b[10].to_int() << 16) |
      (b[11].to_int() << 24)
  }
  let sb = StringBuilder()
  if neg {
    sb.write_char('-')
  }
  sb.write_string(pad2(days * 24 + hour))
  sb.write_char(':')
  sb.write_string(pad2(minute))
  sb.write_char(':')
  sb.write_string(pad2(second))
  if micros != 0 {
    sb.write_char('.')
    sb.write_string(pad_left(micros.to_string(), 6))
  }
  @moondb.Value::Time(sb.to_string())
}

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0" + n.to_string()
  } else {
    n.to_string()
  }
}

///|
fn pad4(n : Int32) -> String {
  pad_left(n.to_string(), 4)
}

///|
fn pad_left(s : String, width : Int32) -> String {
  let mut pad = width - s.length()
  let sb = StringBuilder()
  while pad > 0 {
    sb.write_char('0')
    pad -= 1
  }
  sb.write_string(s)
  sb.to_string()
}
