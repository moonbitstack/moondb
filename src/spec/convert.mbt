// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A MoonBit value that binds as a parameter.
pub(open) trait ToValue {
  fn to_value(Self) -> Value
}

///|
/// A MoonBit value read back from a cell.
pub(open) trait FromValue {
  fn from_value(Value) -> Self raise DbError
}

///|
fn refuse(got : Value, want : String) -> DbError {
  TypeError(got.kind() + ", not " + want)
}

///|
pub impl ToValue for Value with fn to_value(self) {
  self
}

///|
pub impl FromValue for Value with fn from_value(v) {
  v
}

///|
pub extend Value with ToValue::{to_value}

///|
pub extend Value with FromValue::{from_value}

///|
pub impl ToValue for Bool with fn to_value(self) {
  Bool(self)
}

///|
pub impl FromValue for Bool with fn from_value(v) {
  match v {
    Bool(b) => b
    other => raise refuse(other, "Bool")
  }
}

///|
pub impl ToValue for Int32 with fn to_value(self) {
  Int(self)
}

///|
pub impl FromValue for Int32 with fn from_value(v) {
  match v {
    Int(n) => n
    Int64(n) => n.to_int()
    other => raise refuse(other, "Int")
  }
}

///|
pub impl ToValue for Int64 with fn to_value(self) {
  Int64(self)
}

///|
pub impl FromValue for Int64 with fn from_value(v) {
  match v {
    Int64(n) => n
    Int(n) => n.to_int64()
    other => raise refuse(other, "Int64")
  }
}

///|
pub impl ToValue for Float with fn to_value(self) {
  Float(self)
}

///|
pub impl FromValue for Float with fn from_value(v) {
  match v {
    Float(f) => f
    Double(d) => Float::from_double(d)
    Int(n) => Float::from_int(n)
    Int64(n) => Float::from_double(n.to_double())
    other => raise refuse(other, "Float")
  }
}

///|
pub impl ToValue for Double with fn to_value(self) {
  Double(self)
}

///|
pub impl FromValue for Double with fn from_value(v) {
  match v {
    Double(d) => d
    Float(f) => f.to_double()
    Int(n) => n.to_double()
    Int64(n) => n.to_double()
    other => raise refuse(other, "Double")
  }
}

///|
pub impl ToValue for String with fn to_value(self) {
  Text(self)
}

///|
pub impl FromValue for String with fn from_value(v) {
  match v {
    Text(s) => s
    other => raise refuse(other, "Text")
  }
}

///|
pub impl ToValue for Bytes with fn to_value(self) {
  Blob(self)
}

///|
pub impl FromValue for Bytes with fn from_value(v) {
  match v {
    Blob(b) => b
    other => raise refuse(other, "Blob")
  }
}

///|
pub impl ToValue for Array[Value] with fn to_value(self) {
  Array(self)
}

///|
pub impl FromValue for Array[Value] with fn from_value(v) {
  match v {
    Array(items) => items
    other => raise refuse(other, "Array")
  }
}

///|
pub impl ToValue for FixedArray[Float] with fn to_value(self) {
  Vector(self)
}

///|
pub impl FromValue for FixedArray[Float] with fn from_value(v) {
  match v {
    Vector(xs) => xs
    other => raise refuse(other, "Vector")
  }
}

///|
pub impl[T : ToValue] ToValue for T? with fn to_value(self) {
  match self {
    Some(x) => x.to_value()
    None => Null
  }
}

///|
pub impl[T : FromValue] FromValue for T? with fn from_value(v) {
  match v {
    Null => None
    v => Some(T::from_value(v))
  }
}

///|
fn parse_digits(s : StringView) -> Int32 raise DbError {
  if s.length() == 0 {
    raise TypeError("empty date component")
  }
  let mut acc : Int32 = 0
  for i = 0; i < s.length(); i = i + 1 {
    let ch = s[i]
    if ch < '0' || ch > '9' {
      raise TypeError("invalid date digit")
    }
    acc = acc * 10 + (ch.to_int() - '0'.to_int())
  }
  acc
}

///|
fn parse_date_str(s : String) -> @moondate.Date raise DbError {
  if s.length() == 10 && s[4] == '-' && s[7] == '-' {
    let y = parse_digits(s[:4])
    let m = parse_digits(s[5:7])
    let d = parse_digits(s[8:10])
    return @moondate.Date::new(y, m, d) catch {
      _ => raise TypeError("invalid Date: " + s)
    }
  }
  let mom = @moondate.parse(s) catch {
    _ => raise TypeError("invalid Date: " + s)
  }
  match mom.date() {
    Some(d) => d
    None => raise TypeError("invalid Date: " + s)
  }
}

///|
pub impl ToValue for @moondate.Date with fn to_value(self) {
  Time(self.to_string())
}

///|
pub impl FromValue for @moondate.Date with fn from_value(v) {
  match v {
    Time(s) | Text(s) => parse_date_str(s)
    other => raise refuse(other, "Time/Text Date")
  }
}

///|
pub impl ToValue for @moondate.Time with fn to_value(self) {
  Time(self.to_string())
}

///|
pub impl FromValue for @moondate.Time with fn from_value(v) {
  match v {
    Time(s) | Text(s) => {
      let mom = @moondate.parse(s) catch {
        _ => raise TypeError("invalid Time: " + s)
      }
      mom.time()
    }
    other => raise refuse(other, "Time/Text Time")
  }
}

///|
pub impl ToValue for @moondate.Moment with fn to_value(self) {
  Time(self.isoformat())
}

///|
pub impl FromValue for @moondate.Moment with fn from_value(v) {
  match v {
    Time(s) | Text(s) =>
      @moondate.parse(s) catch {
        _ => raise TypeError("invalid Moment: " + s)
      }
    other => raise refuse(other, "Time/Text Moment")
  }
}

///|
pub impl ToValue for @moondate.Span with fn to_value(self) {
  Int64(self.nanos)
}

///|
pub impl FromValue for @moondate.Span with fn from_value(v) {
  match v {
    Int64(n) => @moondate.Span::new(nanos=n)
    Int(n) => @moondate.Span::new(nanos=n.to_int64())
    other => raise refuse(other, "Int64 Span")
  }
}

///|
pub impl ToValue for @dec.Dec with fn to_value(self) {
  Numeric(self.to_string())
}

///|
pub impl FromValue for @dec.Dec with fn from_value(v) {
  match v {
    Numeric(s) | Text(s) =>
      @dec.Dec::parse(s) catch {
        _ => raise TypeError("invalid Dec: " + s)
      }
    Int(n) => @dec.Dec::of_int(n)
    Int64(n) =>
      @dec.Dec::parse(n.to_string()) catch {
        _ => raise TypeError("invalid Dec: " + n.to_string())
      }
    other => raise refuse(other, "Numeric/Text Dec")
  }
}

///|
pub impl ToValue for @moonnum.Fixed with fn to_value(self) {
  Numeric(self.to_string())
}

///|
pub impl ToValue for @bigint.BigInt with fn to_value(self) {
  Numeric(self.to_string())
}

///|
pub impl FromValue for @bigint.BigInt with fn from_value(v) {
  match v {
    Numeric(s) | Text(s) =>
      @moonnum.parse_int(s) catch {
        _ => raise TypeError("invalid BigInt: " + s)
      }
    Int(n) => @bigint.BigInt::from_int(n)
    Int64(n) => @bigint.BigInt::from_int64(n)
    other => raise refuse(other, "Numeric/Text BigInt")
  }
}

///|
pub impl ToValue for @moonuuid.Uuid with fn to_value(self) {
  Uuid(self.bytes())
}

///|
pub impl FromValue for @moonuuid.Uuid with fn from_value(v) {
  match v {
    Uuid(b) | Blob(b) =>
      @moonuuid.Uuid::of_bytes(b) catch {
        _ => raise TypeError("invalid Uuid bytes")
      }
    Text(s) =>
      @moonuuid.parse(s) catch {
        _ => raise TypeError("invalid Uuid: " + s)
      }
    other => raise refuse(other, "Uuid/Blob/Text")
  }
}
