// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Distance metric functions supported natively by TiDB `VECTOR(D)` columns.
#derive(Eq)
pub(all) enum VectorMetric {
  Cosine
  L2
  L1
  InnerProduct
}

///|
pub extend VectorMetric with Eq::{not_equal, equal}

///|
pub fn VectorMetric::sql_fn(self : VectorMetric) -> String {
  match self {
    Cosine => "VEC_COSINE_DISTANCE"
    L2 => "VEC_L2_DISTANCE"
    L1 => "VEC_L1_DISTANCE"
    InnerProduct => "VEC_NEGATIVE_INNER_PRODUCT"
  }
}

///|
/// Format a `FixedArray[Float]` as TiDB's canonical vector text literal
/// (`[v0,v1,...]`).
pub fn encode_vector(vec : FixedArray[Float]) -> String {
  let parts : Array[String] = []
  for v in vec {
    parts.push(v.to_string())
  }
  "[" + parts.join(",") + "]"
}

///|
/// Wrap a vector as a `@moondb.Value` parameter suitable for binding into a
/// TiDB `VECTOR(D)` column over the MySQL wire protocol.
pub fn vector_param(vec : FixedArray[Float]) -> @moondb.Value {
  @moondb.Value::Text(encode_vector(vec))
}

///|
/// Normalize a `@moondb.Value` for binding over MySQL's wire protocol, turning
/// `Value::Vector` into TiDB's canonical vector text literal while preserving
/// every other variant unchanged.
pub fn normalize_param(value : @moondb.Value) -> @moondb.Value {
  match value {
    @moondb.Value::Vector(v) => vector_param(v)
    @moondb.Value::Null => @moondb.Value::Null
    @moondb.Value::Bool(b) => @moondb.Value::Bool(b)
    @moondb.Value::Int(i) => @moondb.Value::Int(i)
    @moondb.Value::Int64(i) => @moondb.Value::Int64(i)
    @moondb.Value::Float(f) => @moondb.Value::Float(f)
    @moondb.Value::Double(d) => @moondb.Value::Double(d)
    @moondb.Value::Text(s) => @moondb.Value::Text(s)
    @moondb.Value::Blob(b) => @moondb.Value::Blob(b)
    @moondb.Value::Time(t) => @moondb.Value::Time(t)
    @moondb.Value::Numeric(n) => @moondb.Value::Numeric(n)
    @moondb.Value::Uuid(u) => @moondb.Value::Uuid(u)
    @moondb.Value::Json(j) => @moondb.Value::Json(j)
    @moondb.Value::Array(items) => @moondb.Value::Array(items)
  }
}

///|
/// Parse TiDB's vector text representation (`[1, 2.5, -0.25]`) into a
/// `FixedArray[Float]`.
pub fn decode_vector(text : String) -> FixedArray[Float] raise @moondb.DbError {
  let trimmed = text.trim().to_owned()
  guard trimmed.length() >= 2 &&
    trimmed.has_prefix("[") &&
    trimmed.has_suffix("]") else {
    raise @moondb.DbError::TypeError("invalid vector literal: " + trimmed)
  }
  let inner = trimmed[1:trimmed.length() - 1].trim().to_owned()
  if inner.is_empty() {
    return FixedArray::from_array([])
  }
  let out : Array[Float] = []
  for part in inner.split(",") {
    let token = part.trim().to_owned()
    if token.is_empty() {
      raise @moondb.DbError::TypeError("empty element in vector literal")
    }
    let parsed = @string.parse_double(token) catch {
      _ => raise @moondb.DbError::TypeError("invalid float in vector: " + token)
    }
    if parsed.is_nan() || parsed.is_inf() {
      raise @moondb.DbError::TypeError(
        "non-finite float in vector literal: " + token,
      )
    }
    out.push(Float::from_double(parsed))
  }
  FixedArray::from_array(out)
}

///|
/// Extract a `FixedArray[Float]` vector from any compatible `@moondb.Value`.
pub fn decode_vector_value(
  value : @moondb.Value,
) -> FixedArray[Float] raise @moondb.DbError {
  match value {
    @moondb.Value::Vector(v) => v
    @moondb.Value::Text(s) | @moondb.Value::Json(s) => decode_vector(s)
    @moondb.Value::Blob(b) => {
      let chars : Array[Char] = []
      for byte in b {
        chars.push(byte.to_int().unsafe_to_char())
      }
      decode_vector(String::from_array(chars))
    }
    @moondb.Value::Array(items) => {
      let out : Array[Float] = []
      for item in items {
        match item {
          @moondb.Value::Float(f) => out.push(f)
          @moondb.Value::Double(d) => out.push(Float::from_double(d))
          @moondb.Value::Int(i) => out.push(Float::from_int(i))
          @moondb.Value::Int64(i) => out.push(Float::from_int64(i))
          _ =>
            raise @moondb.DbError::TypeError(
              "vector array element must be numeric, got " + item.kind(),
            )
        }
      }
      FixedArray::from_array(out)
    }
    @moondb.Value::Null
    | @moondb.Value::Bool(_)
    | @moondb.Value::Int(_)
    | @moondb.Value::Int64(_)
    | @moondb.Value::Float(_)
    | @moondb.Value::Double(_)
    | @moondb.Value::Time(_)
    | @moondb.Value::Numeric(_)
    | @moondb.Value::Uuid(_) =>
      raise @moondb.DbError::TypeError(
        "expected vector value, got " + value.kind(),
      )
  }
}

///|
/// Build a TiDB `VECTOR(dim)` column type definition.
pub fn vector_column_type(dim : Int32) -> String raise @moondb.DbError {
  guard dim > 0 else {
    raise @moondb.DbError::QueryError("VECTOR dimension must be positive")
  }
  "VECTOR(" + dim.to_string() + ")"
}

///|
/// Build a TiDB vector distance expression, e.g.
/// ``VEC_COSINE_DISTANCE(`embedding`, '[0.1,0.2,0.3]')``.
pub fn vector_distance_sql(
  metric : VectorMetric,
  column : String,
  query_vec : FixedArray[Float],
) -> String {
  metric.sql_fn() +
  "(" +
  @moondb.tidb_spec.quote_ident(column) +
  ", '" +
  encode_vector(query_vec) +
  "')"
}

///|
/// Build a top-k vector similarity search query for TiDB.
pub fn vector_search_sql(
  table : String,
  column : String,
  query_vec : FixedArray[Float],
  metric~ : VectorMetric = Cosine,
  limit~ : Int32 = 10,
  select_columns~ : Array[String] = [],
) -> String raise @moondb.DbError {
  let tbl = table.trim().to_owned()
  let col = column.trim().to_owned()
  guard !tbl.is_empty() else {
    raise @moondb.DbError::QueryError("table name must not be empty")
  }
  guard !col.is_empty() else {
    raise @moondb.DbError::QueryError("vector column name must not be empty")
  }
  guard limit > 0 else {
    raise @moondb.DbError::QueryError("vector search LIMIT must be positive")
  }
  let quoted_col = @moondb.tidb_spec.quote_ident(col)
  let cols_sql = if select_columns.is_empty() {
    quoted_col
  } else {
    let quoted : Array[String] = []
    for c in select_columns {
      quoted.push(@moondb.tidb_spec.quote_ident(c.trim().to_owned()))
    }
    quoted.join(", ")
  }
  let dist = vector_distance_sql(metric, col, query_vec)
  "SELECT " +
  cols_sql +
  ", " +
  dist +
  " AS distance FROM " +
  @moondb.tidb_spec.quote_ident(tbl) +
  " ORDER BY distance ASC LIMIT " +
  limit.to_string()
}

///|
/// Reference cosine distance (`1 - (a · b) / (‖a‖ ‖b‖)`) matching TiDB's
/// `VEC_COSINE_DISTANCE` semantics for local checks and tests.
pub fn cosine_distance(
  a : FixedArray[Float],
  b : FixedArray[Float],
) -> Double raise @moondb.DbError {
  guard a.length() == b.length() else {
    raise @moondb.DbError::TypeError("vector dimensions do not match")
  }
  guard a.length() > 0 else {
    raise @moondb.DbError::TypeError("vector must not be empty")
  }
  let mut dot = 0.0
  let mut norm_a = 0.0
  let mut norm_b = 0.0
  for i in 0..<a.length() {
    let x = a[i].to_double()
    let y = b[i].to_double()
    dot += x * y
    norm_a += x * x
    norm_b += y * y
  }
  let denom = norm_a.sqrt() * norm_b.sqrt()
  guard denom > 0.0 else {
    raise @moondb.DbError::TypeError(
      "cosine distance is undefined for zero vector",
    )
  }
  1.0 - dot / denom
}
