// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A single dialect-neutral database value crossing the driver boundary in
/// either direction. Parameters travel in as `Value`s (bound out-of-band, never
/// spliced into SQL text) and result cells come back as `Value`s.
#derive(Eq, Debug)
pub(all) enum Value {
  Null
  Bool(Bool)
  Int(Int32)
  Int64(Int64)
  Float(Float)
  Double(Double)
  Text(String)
  Blob(Bytes)
  Time(String)
  Numeric(String)
  Uuid(Bytes)
  Json(String)
  Array(Array[Value])
  Vector(FixedArray[Float])
}

///|
/// The variant name (`"Null"`, `"Int"`, `"Vector"`, ...) for `TypeError` text.
pub fn Value::kind(self : Value) -> String {
  match self {
    Null => "Null"
    Bool(_) => "Bool"
    Int(_) => "Int"
    Int64(_) => "Int64"
    Float(_) => "Float"
    Double(_) => "Double"
    Text(_) => "Text"
    Blob(_) => "Blob"
    Time(_) => "Time"
    Numeric(_) => "Numeric"
    Uuid(_) => "Uuid"
    Json(_) => "Json"
    Array(_) => "Array"
    Vector(_) => "Vector"
  }
}

///|
/// Whether this value is SQL `NULL`.
pub fn Value::is_null(self : Value) -> Bool {
  self is Null
}

///|
/// Render this value as JSON text.
pub fn Value::json_text(self : Value) -> String {
  let sb = StringBuilder()
  write_json(sb, self)
  sb.to_string()
}

///|
fn write_json(sb : StringBuilder, v : Value) -> Unit {
  match v {
    Null => sb.write_string("null")
    Bool(b) => sb.write_string(if b { "true" } else { "false" })
    Int(n) => sb.write_string(n.to_string())
    Int64(n) => sb.write_string(n.to_string())
    Float(f) => sb.write_string(f.to_string())
    Double(d) => sb.write_string(d.to_string())
    Text(s) | Time(s) | Numeric(s) => write_json_string(sb, s)
    Blob(b) => write_json_string(sb, bytes_to_hex(b))
    Uuid(b) => write_json_string(sb, bytes_to_hex(b))
    Json(s) => sb.write_string(s)
    Array(items) => {
      sb.write_char('[')
      for i in 0..<items.length() {
        if i > 0 {
          sb.write_char(',')
        }
        write_json(sb, items[i])
      }
      sb.write_char(']')
    }
    Vector(xs) => {
      sb.write_char('[')
      for i in 0..<xs.length() {
        if i > 0 {
          sb.write_char(',')
        }
        sb.write_string(xs[i].to_string())
      }
      sb.write_char(']')
    }
  }
}

///|
fn write_json_string(sb : StringBuilder, s : String) -> Unit {
  sb.write_char('"')
  for i in 0..<s.length() {
    let c = s[i]
    let ci = c.to_int()
    if ci == 34 {
      sb.write_string("\\\"")
    } else if ci == 92 {
      sb.write_string("\\\\")
    } else if ci == 10 {
      sb.write_string("\\n")
    } else if ci == 13 {
      sb.write_string("\\r")
    } else if ci == 9 {
      sb.write_string("\\t")
    } else if ci < 32 {
      sb.write_string("\\u00")
      sb.write_string(hex_byte(ci))
    } else {
      sb.write_char(c.unsafe_to_char())
    }
  }
  sb.write_char('"')
}

///|
fn hex_byte(n : Int32) -> String {
  let digits : Array[String] = [
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
  ]
  digits[n / 16 % 16] + digits[n % 16]
}

///|
pub fn bytes_to_hex(b : Bytes) -> String {
  let sb = StringBuilder()
  for i in 0..<b.length() {
    sb.write_string(hex_byte(b[i].to_int()))
  }
  sb.to_string()
}

///|
pub impl Show for Value with fn output(self : Value, logger : &Logger) -> Unit {
  match self {
    Null => logger.write_string("Null")
    Bool(b) => logger.write_string("Bool(" + b.to_string() + ")")
    Int(v) => logger.write_string("Int(" + v.to_string() + ")")
    Int64(v) => logger.write_string("Int64(" + v.to_string() + ")")
    Float(v) => logger.write_string("Float(" + v.to_string() + ")")
    Double(v) => logger.write_string("Double(" + v.to_string() + ")")
    Text(v) => {
      logger.write_string("Text(\"")
      logger.write_string(v)
      logger.write_string("\")")
    }
    Blob(v) => logger.write_string("Blob(" + v.length().to_string() + " bytes)")
    Time(v) => {
      logger.write_string("Time(\"")
      logger.write_string(v)
      logger.write_string("\")")
    }
    Numeric(v) => logger.write_string("Numeric(" + v + ")")
    Uuid(v) => logger.write_string("Uuid(" + v.length().to_string() + " bytes)")
    Json(v) => {
      logger.write_string("Json(")
      logger.write_string(v)
      logger.write_string(")")
    }
    Array(v) =>
      logger.write_string("Array(" + v.length().to_string() + " items)")
    Vector(v) =>
      logger.write_string("Vector(" + v.length().to_string() + " dims)")
  }
}

///|
pub extend Value with Eq::{not_equal, equal}

///|
pub extend Value with Debug::{to_repr}

///|
pub extend Value with Show::{to_string, output}
