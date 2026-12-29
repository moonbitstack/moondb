// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// PostgreSQL array OID lookup, literal formatting, and text parser.

///|
/// The element OID of a PostgreSQL array type, or `None` for a non-array OID.
fn array_element_oid(oid : Int32) -> Int32? {
  if oid == 1000 {
    Some(OID_BOOL)
  } else if oid == 1005 {
    Some(OID_INT2)
  } else if oid == 1007 {
    Some(OID_INT4)
  } else if oid == 1016 {
    Some(OID_INT8)
  } else if oid == 1021 {
    Some(OID_FLOAT4)
  } else if oid == 1022 {
    Some(OID_FLOAT8)
  } else if oid == 1009 {
    Some(25)
  } else if oid == 1015 {
    Some(1043)
  } else if oid == 1231 {
    Some(OID_NUMERIC)
  } else if oid == 2951 {
    Some(OID_UUID)
  } else if oid == 3807 {
    Some(OID_JSONB)
  } else if oid == 1115 {
    Some(OID_TIMESTAMP)
  } else if oid == 1185 {
    Some(OID_TIMESTAMPTZ)
  } else if oid == 1182 {
    Some(OID_DATE)
  } else {
    None
  }
}

///|
/// A PostgreSQL array literal (`{...}`) for an `Array` value bound as a parameter.
fn array_literal(items : Array[Value]) -> String {
  let sb = StringBuilder()
  sb.write_char('{')
  for i in 0..<items.length() {
    if i > 0 {
      sb.write_char(',')
    }
    match items[i] {
      @moondb.Value::Null => sb.write_string("NULL")
      @moondb.Value::Array(inner) => sb.write_string(array_literal(inner))
      @moondb.Value::Text(s) => write_array_element(sb, s)
      @moondb.Value::Time(s) => write_array_element(sb, s)
      @moondb.Value::Numeric(s) => sb.write_string(s)
      @moondb.Value::Json(s) => write_array_element(sb, s)
      @moondb.Value::Uuid(b) => write_array_element(sb, uuid_text(b))
      @moondb.Value::Bool(v) => sb.write_string(if v { "t" } else { "f" })
      @moondb.Value::Int(n) => sb.write_string(n.to_string())
      @moondb.Value::Int64(n) => sb.write_string(n.to_string())
      @moondb.Value::Float(f) => sb.write_string(f.to_double().to_string())
      @moondb.Value::Double(d) => sb.write_string(d.to_string())
      @moondb.Value::Blob(b) =>
        write_array_element(sb, "\\x" + @base16.encode(b[:]).to_lower())
      @moondb.Value::Vector(vec) =>
        write_array_element(sb, encode_vector_text(vec))
    }
  }
  sb.write_char('}')
  sb.to_string()
}

///|
fn write_array_element(sb : StringBuilder, s : String) -> Unit {
  sb.write_char('"')
  for i in 0..<s.length() {
    let c = s[i]
    if c.to_int() == 92 || c.to_int() == 34 {
      sb.write_char('\\')
    }
    sb.write_char(c.unsafe_to_char())
  }
  sb.write_char('"')
}

///|
/// Parse PostgreSQL's array text (`{a,b,"c,d",NULL}`) into elementwise values,
/// decoding each through `decode_value` with the element type.
fn parse_array_text(raw : String, elem_oid : Int32) -> Array[Value] {
  let items : Array[Value] = []
  let n = raw.length()
  let mut i = 0
  if i < n && raw[i].to_int() == 123 {
    i += 1
  }
  while i < n {
    while i < n && is_ws_char(raw[i]) {
      i += 1
    }
    if i >= n {
      break
    }
    let c = raw[i].to_int()
    if c == 125 {
      break
    }
    if c == 44 {
      i += 1
      continue
    }
    if c == 123 {
      let (sub, next) = scan_nested_array(raw, i)
      items.push(@moondb.Value::Array(parse_array_text(sub, elem_oid)))
      i = next
    } else if c == 34 {
      let (s, next) = scan_quoted_array_element(raw, i)
      items.push(decode_value(elem_oid, false, s))
      i = next
    } else {
      let (token, next) = scan_unquoted_array_element(raw, i)
      if token == "NULL" {
        items.push(@moondb.Value::Null)
      } else {
        items.push(decode_value(elem_oid, false, token))
      }
      i = next
    }
  }
  items
}

///|
fn is_ws_char(c : UInt16) -> Bool {
  let ci = c.to_int()
  ci == 32 || ci == 9 || ci == 10 || ci == 13
}

///|
fn scan_quoted_array_element(raw : String, start : Int32) -> (String, Int32) {
  let sb = StringBuilder()
  let n = raw.length()
  let mut i = start + 1
  while i < n {
    let c = raw[i]
    if c.to_int() == 92 && i + 1 < n {
      i += 1
      sb.write_char(raw[i].unsafe_to_char())
      i += 1
    } else if c.to_int() == 34 {
      i += 1
      break
    } else {
      sb.write_char(c.unsafe_to_char())
      i += 1
    }
  }
  (sb.to_string(), i)
}

///|
fn scan_unquoted_array_element(raw : String, start : Int32) -> (String, Int32) {
  let sb = StringBuilder()
  let n = raw.length()
  let mut i = start
  while i < n {
    let c = raw[i].to_int()
    if c == 44 || c == 125 {
      break
    }
    sb.write_char(raw[i].unsafe_to_char())
    i += 1
  }
  (sb.to_string().trim().to_owned(), i)
}

///|
fn scan_nested_array(raw : String, start : Int32) -> (String, Int32) {
  let n = raw.length()
  let mut depth = 0
  let mut i = start
  let mut in_quote = false
  while i < n {
    let c = raw[i].to_int()
    if in_quote {
      if c == 92 && i + 1 < n {
        i += 2
        continue
      }
      if c == 34 {
        in_quote = false
      }
      i += 1
    } else if c == 34 {
      in_quote = true
      i += 1
    } else if c == 123 {
      depth += 1
      i += 1
    } else if c == 125 {
      depth -= 1
      i += 1
      if depth == 0 {
        return (raw[start:i].to_owned(), i)
      }
    } else {
      i += 1
    }
  }
  (raw[start:n].to_owned(), n)
}
