// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Binding a `Value` array onto a compiled statement. Every variant maps to a SQLite
// storage class out-of-band — nothing is ever spliced into the SQL text — which is what
// makes the same code serve the C amalgamation and the wasm build.

///|
/// Encode a fixed-length float vector as little-endian IEEE-754 float32 bytes
/// (the native wire layout expected by `sqlite-vec`).
pub fn vec_to_blob(vec : FixedArray[Float]) -> Bytes {
  let buf = Bytes::makei(vec.length() * 4, i => {
    let bits = vec[i / 4].reinterpret_as_int()
    let shift = i % 4 * 8
    ((bits >> shift) & 0xFF).to_byte()
  })
  buf
}

///|
/// Decode little-endian IEEE-754 float32 bytes back into a `FixedArray[Float]`.
/// Raises `@moondb.DbError::TypeError` when the byte length is not a multiple of 4.
pub fn blob_to_vec(bytes : Bytes) -> FixedArray[Float] raise @moondb.DbError {
  if bytes.length() % 4 != 0 {
    raise @moondb.DbError::TypeError(
      "vector blob length must be a multiple of 4, got " +
      bytes.length().to_string(),
    )
  }
  let n = bytes.length() / 4
  FixedArray::makei(n, i => {
    let o = i * 4
    let b0 = bytes[o].to_int()
    let b1 = bytes[o + 1].to_int()
    let b2 = bytes[o + 2].to_int()
    let b3 = bytes[o + 3].to_int()
    let bits = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    Float::reinterpret_from_int(bits)
  })
}

///|
/// Bind each `@moondb.Value` to its 1-based SQLite parameter slot.
///
/// A statement can be given more values than it has slots. SQLite answers the extra bind
/// with SQLITE_RANGE and carries on, so the driver has to look: silently dropping the
/// surplus would run the statement with a different set of values than the caller passed.
fn bind_params(
  st : Int64,
  params : Array[@moondb.Value],
) -> Unit raise @moondb.DbError {
  for i = 0; i < params.length(); i = i + 1 {
    let idx = i + 1
    let value = params[i]
    let rc = match value {
      @moondb.Value::Null => ffi_bind_null(st, idx)
      @moondb.Value::Bool(v) => ffi_bind_int(st, idx, if v { 1 } else { 0 })
      @moondb.Value::Int(v) => ffi_bind_int(st, idx, v)
      @moondb.Value::Int64(v) => ffi_bind_int64(st, idx, v)
      @moondb.Value::Float(v) => ffi_bind_double(st, idx, v.to_double())
      @moondb.Value::Double(v) => ffi_bind_double(st, idx, v)
      @moondb.Value::Text(v) => ffi_bind_text(st, idx, @utf8.encode(v))
      @moondb.Value::Blob(v) => ffi_bind_blob(st, idx, v)
      @moondb.Value::Time(v) => ffi_bind_text(st, idx, @utf8.encode(v))
      @moondb.Value::Numeric(v) => ffi_bind_text(st, idx, @utf8.encode(v))
      @moondb.Value::Uuid(v) => ffi_bind_blob(st, idx, v)
      @moondb.Value::Json(v) => ffi_bind_text(st, idx, @utf8.encode(v))
      @moondb.Value::Array(_) =>
        ffi_bind_text(st, idx, @utf8.encode(value.json_text()))
      @moondb.Value::Vector(xs) => ffi_bind_blob(st, idx, vec_to_blob(xs))
    }
    if rc != sqlite_ok {
      raise_code(
        rc,
        "cannot bind value " +
        idx.to_string() +
        " of " +
        params.length().to_string() +
        " to a statement with " +
        ffi_bind_parameter_count(st).to_string() +
        " placeholder(s)",
      )
    }
  }
}
