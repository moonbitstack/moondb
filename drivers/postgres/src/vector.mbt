// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// pgvector wire-format codecs (text `[1,2,3]` and binary: u16 dim, u16 unused=0,
// followed by `dim` big-endian IEEE 754 float32 values) plus runtime OID discovery.

///|
/// Encode a fixed-length float32 vector into pgvector text literal `[x,y,z]`.
pub fn encode_vector_text(vec : FixedArray[Float]) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i in 0..<vec.length() {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(vec[i].to_double().to_string())
  }
  sb.write_char(']')
  sb.to_string()
}

///|
/// Parse a pgvector text literal `[x,y,z]` into a `FixedArray[Float]`.
/// Returns `None` if malformed.
pub fn decode_vector_text(raw : String) -> FixedArray[Float]? {
  let trimmed = raw.trim()
  if trimmed.length() < 2 {
    return None
  }
  if trimmed[0] != '[' || trimmed[trimmed.length() - 1] != ']' {
    return None
  }
  let body = trimmed[1:trimmed.length() - 1].trim()
  if body.length() == 0 {
    return Some([])
  }
  let out : Array[Float] = []
  for part in body.split(",") {
    let token = part.trim().to_owned()
    match parse_double(token) {
      Some(d) => out.push(Float::from_double(d))
      None => return None
    }
  }
  Some(FixedArray::from_array(out))
}

///|
/// Encode a `FixedArray[Float]` in pgvector binary format:
/// `dim : u16`, `unused : u16 (= 0)`, then `dim` big-endian IEEE 754 float32s.
pub fn encode_vector_binary(vec : FixedArray[Float]) -> Bytes {
  let buf = Buffer()
  @fixed.write_u16(buf, vec.length())
  @fixed.write_u16(buf, 0)
  for i in 0..<vec.length() {
    @fixed.write_i32(buf, vec[i].reinterpret_as_int())
  }
  buf.to_bytes()
}

///|
/// Decode a pgvector binary cell (`dim : u16`, `unused : u16`, `dim` × be f32).
pub fn decode_vector_binary(raw : Bytes) -> FixedArray[Float] raise DbError {
  guard raw.length() >= 4 else {
    raise @moondb.DbError::QueryError("protocol: short pgvector binary header")
  }
  let dim = @fixed.read_u16(raw[:], at=0).unwrap_or(0)
  let unused = @fixed.read_u16(raw[:], at=2).unwrap_or(0)
  guard unused == 0 else {
    raise @moondb.DbError::QueryError(
      "protocol: unsupported pgvector header flag " + unused.to_string(),
    )
  }
  guard raw.length() == 4 + dim * 4 else {
    raise @moondb.DbError::QueryError(
      "protocol: pgvector binary length mismatch for dim " + dim.to_string(),
    )
  }
  let out : FixedArray[Float] = FixedArray::make(dim, 0.0)
  for i in 0..<dim {
    match @fixed.read_i32(raw[:], at=4 + i * 4) {
      Some(bits) => out[i] = Float::reinterpret_from_int(bits)
      None =>
        raise @moondb.DbError::QueryError("protocol: short pgvector element")
    }
  }
  out
}

///|
/// Register the `pgvector` type OID on this connection manually.
pub fn PgConn::register_vector_oid(self : PgConn, oid : Int32) -> Unit {
  self.vector_oid = oid
}

///|
/// Return the currently registered `pgvector` type OID (`0` if unknown).
pub fn PgConn::vector_oid(self : PgConn) -> Int32 {
  self.vector_oid
}

///|
/// Query `pg_type` for the `vector` extension OID and cache it on this
/// connection. Returns `Some(oid)` when `pgvector` is installed, or `None`.
pub async fn PgConn::discover_vector_oid(self : PgConn) -> Int32? raise DbError {
  let rows = self.query(
    "SELECT oid::int4 FROM pg_type WHERE typname = 'vector' LIMIT 1",
    [],
  )
  if rows.is_empty() {
    return None
  }
  let oid = match rows[0].values[0] {
    @moondb.Value::Int(n) => n
    @moondb.Value::Int64(n) => n.to_int()
    @moondb.Value::Text(s) =>
      match parse_int(s) {
        Some(n) => n
        None => return None
      }
    _ => return None
  }
  self.vector_oid = oid
  Some(oid)
}
