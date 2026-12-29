// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Binary result decoding — PostgreSQL protocol §55.7 "Data Formats".

///|
/// Whether a column of type `oid` is requested in binary format when the caller
/// asks for binary results.
fn uses_binary(oid : Int32, vector_oid~ : Int32 = 0) -> Bool {
  if vector_oid != 0 && oid == vector_oid {
    return true
  }
  match oid {
    OID_BOOL
    | OID_BYTEA
    | OID_INT8
    | OID_INT2
    | OID_INT4
    | OID_FLOAT8
    | 25
    // text
    | OID_NAME
    | OID_BPCHAR
    | OID_VARCHAR
    | OID_JSON
    | OID_JSONB
    | OID_DATE
    | OID_TIME
    | OID_TIMETZ
    | OID_TIMESTAMP
    | OID_NUMERIC
    | OID_UUID => true
    _ =>
      match array_element_oid(oid) {
        Some(elem) => uses_binary(elem, vector_oid~)
        None => false
      }
  }
}

///|
/// Decode one binary-format result cell tagged with its column `oid`.
fn decode_binary(
  oid : Int32,
  raw : Bytes,
  vector_oid~ : Int32 = 0,
) -> Value raise DbError {
  if vector_oid != 0 && oid == vector_oid {
    return @moondb.Value::Vector(decode_vector_binary(raw))
  }
  if oid == OID_BOOL {
    @moondb.Value::Bool(binary_i8(raw) != 0)
  } else if oid == OID_INT2 {
    @moondb.Value::Int(binary_i16(raw))
  } else if oid == OID_INT4 {
    @moondb.Value::Int(binary_i32(raw))
  } else if oid == OID_INT8 {
    @moondb.Value::Int64(binary_i64(raw))
  } else if oid == OID_FLOAT8 {
    @moondb.Value::Double(binary_f64(raw))
  } else if oid == OID_BYTEA {
    @moondb.Value::Blob(raw)
  } else if oid == 25 ||
    oid == OID_NAME ||
    oid == OID_BPCHAR ||
    oid == OID_VARCHAR {
    @moondb.Value::Text(utf8_decode(raw))
  } else if oid == OID_JSON {
    @moondb.Value::Json(utf8_decode(raw))
  } else if oid == OID_JSONB {
    guard raw.length() >= 1 && raw[0].to_int() == 1 else {
      raise @moondb.DbError::QueryError(
        "protocol: unsupported jsonb binary version",
      )
    }
    @moondb.Value::Json(utf8_decode(raw[1:].to_owned()))
  } else if oid == OID_UUID {
    guard raw.length() == 16 else {
      raise @moondb.DbError::QueryError("protocol: a uuid cell is 16 bytes")
    }
    @moondb.Value::Uuid(raw)
  } else if oid == OID_DATE {
    @moondb.Value::Time(date_text(binary_i32(raw).to_int64()))
  } else if oid == OID_TIME {
    @moondb.Value::Time(time_of_day_text(binary_i64(raw)))
  } else if oid == OID_TIMETZ {
    guard raw.length() == 12 else {
      raise @moondb.DbError::QueryError("protocol: a timetz cell is 12 bytes")
    }
    @moondb.Value::Time(
      time_of_day_text(binary_i64(raw)) + zone_text(binary_i32_at(raw, 8)),
    )
  } else if oid == OID_TIMESTAMP {
    @moondb.Value::Time(timestamp_text(binary_i64(raw)))
  } else if oid == OID_NUMERIC {
    @moondb.Value::Numeric(numeric_text(raw))
  } else {
    match array_element_oid(oid) {
      Some(_) => @moondb.Value::Array(binary_array(raw, vector_oid~))
      None =>
        raise @moondb.DbError::QueryError(
          "protocol: no binary decoder for type OID " + oid.to_string(),
        )
    }
  }
}

///|
fn binary_i8(raw : Bytes) -> Int32 raise DbError {
  guard raw.length() >= 1 else {
    raise @moondb.DbError::QueryError("protocol: short binary cell")
  }
  raw[0].to_int()
}

///|
fn binary_i16(raw : Bytes) -> Int32 raise DbError {
  match @fixed.read_i16(raw[:]) {
    Some(v) => v
    None => raise @moondb.DbError::QueryError("protocol: short binary cell")
  }
}

///|
fn binary_i32(raw : Bytes) -> Int32 raise DbError {
  binary_i32_at(raw, 0)
}

///|
fn binary_i32_at(raw : Bytes, at : Int32) -> Int32 raise DbError {
  match @fixed.read_i32(raw[:], at~) {
    Some(v) => v
    None => raise @moondb.DbError::QueryError("protocol: short binary cell")
  }
}

///|
fn binary_i64(raw : Bytes) -> Int64 raise DbError {
  match @fixed.read_i64(raw[:]) {
    Some(v) => v
    None => raise @moondb.DbError::QueryError("protocol: short binary cell")
  }
}

///|
fn binary_f64(raw : Bytes) -> Double raise DbError {
  match @fixed.read_f64(raw[:]) {
    Some(v) => v
    None => raise @moondb.DbError::QueryError("protocol: short binary cell")
  }
}

///|
fn binary_array(
  raw : Bytes,
  vector_oid~ : Int32 = 0,
) -> Array[Value] raise DbError {
  guard raw.length() >= 12 else {
    raise @moondb.DbError::QueryError("protocol: short array header")
  }
  let ndim = binary_i32_at(raw, 0)
  let elem_oid = binary_i32_at(raw, 8)
  guard ndim >= 0 && ndim <= 6 else {
    raise @moondb.DbError::QueryError(
      "protocol: array with " + ndim.to_string() + " dimensions",
    )
  }
  if ndim == 0 {
    return []
  }
  guard raw.length() >= 12 + ndim * 8 else {
    raise @moondb.DbError::QueryError("protocol: short array dimensions")
  }
  let dims : Array[Int32] = []
  for i in 0..<ndim {
    dims.push(binary_i32_at(raw, 12 + i * 8))
  }
  let reader = BinaryCursor::{ data: raw, pos: 12 + ndim * 8, }
  read_array_dim(reader, dims, 0, elem_oid, vector_oid)
}

///|
priv struct BinaryCursor {
  data : Bytes
  mut pos : Int32
}

///|
fn read_array_dim(
  reader : BinaryCursor,
  dims : Array[Int32],
  level : Int32,
  elem_oid : Int32,
  vector_oid : Int32,
) -> Array[Value] raise DbError {
  let items : Array[Value] = []
  let count = dims[level]
  for _ in 0..<count {
    if level == dims.length() - 1 {
      let len = reader.i32()
      if len < 0 {
        items.push(@moondb.Value::Null)
      } else {
        items.push(decode_binary(elem_oid, reader.take(len), vector_oid~))
      }
    } else {
      items.push(
        @moondb.Value::Array(
          read_array_dim(reader, dims, level + 1, elem_oid, vector_oid),
        ),
      )
    }
  }
  items
}

///|
fn BinaryCursor::i32(self : BinaryCursor) -> Int32 raise DbError {
  guard self.pos <= self.data.length() - 4 else {
    raise @moondb.DbError::QueryError("protocol: read past end of array cell")
  }
  let v = binary_i32_at(self.data, self.pos)
  self.pos += 4
  v
}

///|
fn BinaryCursor::take(self : BinaryCursor, n : Int32) -> Bytes raise DbError {
  guard n >= 0 && n <= self.data.length() - self.pos else {
    raise @moondb.DbError::QueryError("protocol: read past end of array cell")
  }
  let out = self.data[self.pos:self.pos + n].to_owned()
  self.pos += n
  out
}
