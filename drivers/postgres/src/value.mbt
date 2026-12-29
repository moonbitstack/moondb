// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Type-value round-tripping in the wire's *text* format, which is the default for
// both directions. Parameters are always bound as text; results are text unless the
// caller asks for binary, and then only the types binary.mbt can reproduce exactly.
// PostgreSQL type OIDs are stable, well-known integers.

///|
/// The `pg_type` OID of `bool`, as a column description reports it.
pub const OID_BOOL : Int32 = 16

///|
/// The `pg_type` OID of `bytea`, as a column description reports it.
pub const OID_BYTEA : Int32 = 17

///|
/// The `pg_type` OID of `name` (an identifier column).
pub const OID_NAME : Int32 = 19

///|
/// The `pg_type` OID of `int8`, as a column description reports it.
pub const OID_INT8 : Int32 = 20

///|
/// The `pg_type` OID of `int2`, as a column description reports it.
pub const OID_INT2 : Int32 = 21

///|
/// The `pg_type` OID of `int4`, as a column description reports it.
pub const OID_INT4 : Int32 = 23

///|
/// The `pg_type` OID of `float4`, as a column description reports it.
pub const OID_FLOAT4 : Int32 = 700

///|
/// The `pg_type` OID of `float8`, as a column description reports it.
pub const OID_FLOAT8 : Int32 = 701

///|
/// The `pg_type` OID of `json`.
pub const OID_JSON : Int32 = 114

///|
/// The `pg_type` OID of `jsonb`.
pub const OID_JSONB : Int32 = 3802

///|
/// The `pg_type` OID of `char(n)` (blank-padded).
pub const OID_BPCHAR : Int32 = 1042

///|
/// The `pg_type` OID of `varchar`.
pub const OID_VARCHAR : Int32 = 1043

///|
/// The `pg_type` OID of `date`.
pub const OID_DATE : Int32 = 1082

///|
/// The `pg_type` OID of `time`.
pub const OID_TIME : Int32 = 1083

///|
/// The `pg_type` OID of `timetz`.
pub const OID_TIMETZ : Int32 = 1266

///|
/// The `pg_type` OID of `timestamp`.
pub const OID_TIMESTAMP : Int32 = 1114

///|
/// The `pg_type` OID of `timestamptz`.
pub const OID_TIMESTAMPTZ : Int32 = 1184

///|
/// The `pg_type` OID of `numeric`.
pub const OID_NUMERIC : Int32 = 1700

///|
/// The `pg_type` OID of `uuid`.
pub const OID_UUID : Int32 = 2950

///|
/// Encode a bound parameter to its text-format bytes, or `None` for SQL `NULL`
/// (which the Bind message sends as a length of `-1`). Binding is out-of-band —
/// the value never touches the SQL string — so this is the injection-safe path.
pub fn encode_param(v : Value) -> Bytes? {
  match v {
    @moondb.Value::Null => None
    @moondb.Value::Bool(b) => Some(@utf8.encode(if b { "t" } else { "f" }))
    @moondb.Value::Int(n) => Some(@utf8.encode(n.to_string()))
    @moondb.Value::Int64(n) => Some(@utf8.encode(n.to_string()))
    @moondb.Value::Float(f) => Some(@utf8.encode(f.to_double().to_string()))
    @moondb.Value::Double(d) => Some(@utf8.encode(d.to_string()))
    @moondb.Value::Text(s) => Some(@utf8.encode(s))
    @moondb.Value::Blob(b) =>
      Some(@utf8.encode("\\x" + @base16.encode(b[:]).to_lower()))
    @moondb.Value::Time(s) => Some(@utf8.encode(s))
    @moondb.Value::Numeric(s) => Some(@utf8.encode(s))
    @moondb.Value::Uuid(b) => Some(@utf8.encode(uuid_text(b)))
    @moondb.Value::Json(s) => Some(@utf8.encode(s))
    @moondb.Value::Array(items) => Some(@utf8.encode(array_literal(items)))
    @moondb.Value::Vector(vec) => Some(@utf8.encode(encode_vector_text(vec)))
  }
}

///|
/// Decode a text-format result cell (`raw`, already UTF-8) tagged with its
/// column `oid` into a [`Value`]. `is_null` marks a wire `NULL` (length `-1`),
/// which decodes to `Null` regardless of type.
pub fn decode_value(
  oid : Int32,
  is_null : Bool,
  raw : String,
  vector_oid~ : Int32 = 0,
) -> Value {
  if is_null {
    return @moondb.Value::Null
  }
  if vector_oid != 0 && oid == vector_oid {
    match decode_vector_text(raw) {
      Some(vec) => return @moondb.Value::Vector(vec)
      None => return @moondb.Value::Text(raw)
    }
  }
  if oid == OID_BOOL {
    @moondb.Value::Bool(raw == "t")
  } else if oid == OID_INT2 || oid == OID_INT4 {
    match parse_int(raw) {
      Some(n) => @moondb.Value::Int(n)
      None => @moondb.Value::Text(raw)
    }
  } else if oid == OID_INT8 {
    match parse_int64(raw) {
      Some(n) => @moondb.Value::Int64(n)
      None => @moondb.Value::Text(raw)
    }
  } else if oid == OID_FLOAT4 || oid == OID_FLOAT8 {
    match parse_double(raw) {
      Some(d) => @moondb.Value::Double(d)
      None => @moondb.Value::Text(raw)
    }
  } else if oid == OID_BYTEA {
    @moondb.Value::Blob(decode_bytea(raw))
  } else if oid == OID_NUMERIC {
    @moondb.Value::Numeric(raw)
  } else if oid == OID_UUID {
    @moondb.Value::Uuid(decode_uuid(raw))
  } else if oid == OID_JSON || oid == OID_JSONB {
    @moondb.Value::Json(raw)
  } else if oid == OID_DATE ||
    oid == OID_TIME ||
    oid == OID_TIMETZ ||
    oid == OID_TIMESTAMP ||
    oid == OID_TIMESTAMPTZ {
    @moondb.Value::Time(normalize_timestamp(raw))
  } else {
    match array_element_oid(oid) {
      Some(elem) => @moondb.Value::Array(parse_array_text(raw, elem))
      None => @moondb.Value::Text(raw)
    }
  }
}

///|
/// Format a 16-byte UUID as the canonical `8-4-4-4-12` hex text PostgreSQL
/// accepts for a `uuid` parameter or array element.
fn uuid_text(b : Bytes) -> String {
  let hex = @base16.encode(b[:]).to_lower()
  let sb = StringBuilder()
  for i in 0..<hex.length() {
    if i == 8 || i == 12 || i == 16 || i == 20 {
      sb.write_char('-')
    }
    sb.write_char(hex[i].unsafe_to_char())
  }
  sb.to_string()
}

///|
/// Strip the dashes from a UUID's text form and decode its 16 bytes.
fn decode_uuid(raw : String) -> Bytes {
  let sb = StringBuilder()
  for i in 0..<raw.length() {
    if raw[i].to_int() != 45 {
      sb.write_char(raw[i].unsafe_to_char())
    }
  }
  let clean = sb.to_string()
  @base16.decode_lossy(clean[:])
}

///|
/// PostgreSQL renders a timestamp with a space between date and time; the ISO-8601
/// text `Value::Time` carries uses `T`.
fn normalize_timestamp(raw : String) -> String {
  let n = raw.length()
  if n > 11 && raw[10].to_int() == 32 && raw[11] >= '0' && raw[11] <= '9' {
    raw[0:10].to_owned() + "T" + raw[11:n].to_owned()
  } else {
    raw
  }
}

///|
/// Parse a base-10 `Int`, or `None` if `s` is not a well-formed integer.
pub fn parse_int(s : String) -> Int32? {
  match parse_int64(s) {
    Some(v) => Some(v.to_int())
    None => None
  }
}

///|
/// Parse a base-10 `Int64`, or `None` on any non-digit (after an optional sign).
pub fn parse_int64(s : String) -> Int64? {
  let n = s.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  let mut neg = false
  if s[0] == '-' {
    neg = true
    i = 1
  } else if s[0] == '+' {
    i = 1
  }
  if i >= n {
    return None
  }
  let mut acc : Int64 = 0
  while i < n {
    let c = s[i].to_int()
    if c < 48 || c > 57 {
      return None
    }
    acc = acc * 10 + (c - 48).to_int64()
    i += 1
  }
  Some(if neg { -acc } else { acc })
}

///|
/// Parse a floating-point literal from PostgreSQL text (`123.45`, `-1e10`,
/// `Infinity`, `NaN`), or `None` if malformed.
pub fn parse_double(s : String) -> Double? {
  match s {
    "NaN" => return Some(@double.not_a_number)
    "Infinity" => return Some(@double.infinity)
    "-Infinity" => return Some(@double.neg_infinity)
    _ => ()
  }
  let parsed = Ok(@string.parse_double(s[:])) catch { _ => Err(()) }
  match parsed {
    Ok(d) => Some(d)
    Err(_) => None
  }
}

///|
/// Decode PostgreSQL `bytea` hex text (`\xDEADBEEF`) back to raw bytes. A value
/// not in hex form (legacy escape format) rides back as its UTF-8 bytes.
pub fn decode_bytea(s : String) -> Bytes {
  if s.has_prefix("\\x") {
    @base16.decode_lossy(s[2:])
  } else {
    @utf8.encode(s)
  }
}
