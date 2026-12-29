// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn[T : @moondb.FromValue] decode(v : @moondb.Value) -> Result[T, String] {
  try @moondb.FromValue::from_value(v) catch {
    e => Err(e.to_string())
  } noraise {
    x => Ok(x)
  }
}

///|
test "each Value case round-trips through its MoonBit type" {
  let cases : Array[@moondb.Value] = [
    @moondb.ToValue::to_value(true),
    @moondb.ToValue::to_value((7 : Int32)),
    @moondb.ToValue::to_value(9000000000L),
    @moondb.ToValue::to_value(9.5),
    @moondb.ToValue::to_value("hero"),
    @moondb.ToValue::to_value(b"\xde\xad"),
  ]
  assert_eq(cases, [
    Bool(true),
    Int(7),
    Int64(9000000000),
    Double(9.5),
    Text("hero"),
    Blob(b"\xde\xad"),
  ])
  assert_eq(decode(Bool(true)), Ok(true))
  assert_eq(decode(Int(7)), Ok((7 : Int32)))
  assert_eq(decode(Int64(9000000000)), Ok(9000000000L))
  assert_eq(decode(Double(9.5)), Ok(9.5))
  assert_eq(decode(Text("hero")), Ok("hero"))
  assert_eq(decode(Blob(b"\xde\xad")), Ok(b"\xde\xad"))
}

///|
test "integers widen and narrow as the typed accessors do" {
  assert_eq(decode(Int(7)), Ok(7L))
  assert_eq(decode(Int(7)), Ok(7.0))
  assert_eq(decode(Int64(5000000000)), Ok(5000000000.0))
  assert_eq(decode(Int64(0x1_0000_0005)), Ok((5 : Int32)))
}

///|
test "a mismatch is a TypeError naming both kinds" {
  let r : Result[Int32, String] = decode(Text("x"))
  assert_eq(r, Err("TypeError: Text, not Int"))
  let r : Result[Bool, String] = decode(Int(1))
  assert_eq(r, Err("TypeError: Int, not Bool"))
  let r : Result[String, String] = decode(Null)
  assert_eq(r, Err("TypeError: Null, not Text"))
}

///|
test "an option binds None as NULL and reads NULL as None" {
  let none : Int32? = None
  assert_eq(@moondb.ToValue::to_value(none), Null)
  assert_eq(@moondb.ToValue::to_value(Some("x")), Text("x"))
  assert_eq(decode(Null), Ok((None : Int32?)))
  assert_eq(decode(Int(3)), Ok(Some((3 : Int32))))
  let r : Result[Int32?, String] = decode(Text("3"))
  assert_eq(r, Err("TypeError: Text, not Int"))
}

///|
test "a Value converts to itself" {
  let v : @moondb.Value = Text("raw")
  assert_eq(@moondb.ToValue::to_value(v), v)
  assert_eq(decode(v), Ok(v))
}

///|
test "Row::read names the column it refused" {
  let row : @moondb.Row = {
    columns: ["id", "age", "name"],
    values: [Int(1), Null, Text("x")],
  }
  let id : Int64 = row.read(0)
  let age : Int32? = row.read(1)
  let name : String = row.read_by("name")
  assert_eq((id, age, name), (1L, None, "x"))
  let refused = try {
    let n : Int32 = row.read(2)
    "\{n}"
  } catch {
    e => e.to_string()
  }
  assert_true(refused.has_prefix("TypeError: column 2 is Text, not Int"))
  assert_true(refused.contains("convert_test.mbt"))
}

///|
test "the typed accessors keep their messages" {
  let row : @moondb.Row = { columns: ["a"], values: [Text("x")], }
  let msg = (f : () -> Unit raise @moondb.DbError) => {
    try f() catch {
      e => e.to_string()
    } noraise {
      _ => ""
    }
  }
  assert_true(
    msg(() => ignore(row.int(0))).has_prefix(
      "TypeError: column 0 is Text, not Int",
    ),
  )
  assert_true(msg(() => ignore(row.int(0))).contains("convert_test.mbt"))
  assert_true(
    msg(() => ignore(row.int64(0))).has_prefix(
      "TypeError: column 0 is Text, not Int64",
    ),
  )
  assert_true(
    msg(() => ignore(row.double(0))).has_prefix(
      "TypeError: column 0 is Text, not Double",
    ),
  )
  assert_true(
    msg(() => ignore(row.bool(0))).has_prefix(
      "TypeError: column 0 is Text, not Bool",
    ),
  )
  assert_true(
    msg(() => ignore(row.blob(0))).has_prefix(
      "TypeError: column 0 is Text, not Blob",
    ),
  )
  let row : @moondb.Row = { columns: ["a"], values: [Int(1)], }
  assert_true(
    msg(() => ignore(row.text(0))).has_prefix(
      "TypeError: column 0 is Int, not Text",
    ),
  )
  assert_true(
    msg(() => ignore(row.int(4))).has_prefix(
      "QueryError: column index 4 out of range (row has 1 columns)",
    ),
  )
}

///|
/// A type of the program's own, stored as text.
#derive(Eq, Debug)
priv struct Email(String)

///|
impl @moondb.ToValue for Email with fn to_value(self) {
  let Email(s) = self
  Text(s)
}

///|
impl @moondb.FromValue for Email with fn from_value(v) {
  match v {
    Text(s) if s.contains("@") => Email(s)
    Text(_) => raise TypeError("text without an @, not Email")
    other => raise TypeError(other.kind() + ", not Email")
  }
}

///|
test "a type of the program's own plugs in through the two traits" {
  assert_eq(@moondb.ToValue::to_value(Email("a@b")), Text("a@b"))
  let row : @moondb.Row = {
    columns: ["mail", "bad", "maybe"],
    values: [Text("a@b"), Text("ab"), Null],
  }
  let mail : Email = row.read(0)
  let maybe : Email? = row.read(2)
  assert_eq((mail, maybe), (Email("a@b"), None))
  let refused = try {
    let e : Email = row.read(1)
    ignore(e)
    ""
  } catch {
    e => e.to_string()
  }
  assert_true(
    refused.has_prefix("TypeError: column 1 is text without an @, not Email"),
  )
  assert_true(refused.contains("convert_test.mbt"))
}

///|
test "moondate Date, Moment, and Span round-trip through Value" {
  let d = @moondate.Date::new(2026, 12, 13)
  let dv = @moondb.ToValue::to_value(d)
  assert_eq(dv, Time("2026-12-13"))
  assert_eq(decode(dv), Ok(d))
  assert_eq(decode(Text("2026-12-13T10:15:30Z")), Ok(d))
  let bad_d : Result[@moondate.Date, String] = decode(Text("not-a-date"))
  assert_true(bad_d is Err(_))

  let m = @moondate.parse("2026-12-13T10:15:30Z")
  let mv = @moondb.ToValue::to_value(m)
  assert_eq(decode(mv), Ok(m))
  let bad_m : Result[@moondate.Moment, String] = decode(Int(1))
  assert_eq(bad_m, Err("TypeError: Int, not Time/Text Moment"))

  let sp = @moondate.Span::new(nanos=123456L)
  let sv = @moondb.ToValue::to_value(sp)
  assert_eq(sv, Int64(123456L))
  assert_eq(decode(sv), Ok(sp))
  assert_eq(decode(Int(42)), Ok(@moondate.Span::new(nanos=42L)))
}

///|
test "moonnum Dec, Fixed, and BigInt convert cleanly through Numeric" {
  let dec_val = @dec.Dec::parse("123.45")
  assert_eq(@moondb.ToValue::to_value(dec_val), Numeric("123.45"))
  let d1 : @dec.Dec = @moondb.FromValue::from_value(Numeric("123.45"))
  assert_true(d1 == dec_val)
  let d2 : @dec.Dec = @moondb.FromValue::from_value(Int(7))
  assert_true(d2 == @dec.Dec::of_int(7))
  let d3 : @dec.Dec = @moondb.FromValue::from_value(Int64(99L))
  assert_true(d3 == @dec.Dec::parse("99"))
  let bad_dec : Result[@dec.Dec, String] = decode(Text("abc"))
  assert_true(bad_dec is Err(_))

  let fixed_val = @moonnum.Fixed::of_int(12, 2)
  assert_eq(
    @moondb.ToValue::to_value(fixed_val),
    Numeric(fixed_val.to_string()),
  )

  let big = @moonnum.parse_int("12345678901234567890")
  assert_eq(@moondb.ToValue::to_value(big), Numeric("12345678901234567890"))
  assert_eq(decode(Numeric("12345678901234567890")), Ok(big))
  assert_eq(decode(Int(5)), Ok(@bigint.BigInt::from_int(5)))
}

///|
test "moonuuid Uuid round-trips through Uuid, Blob, and Text" {
  let u = @moonuuid.parse("550e8400-e29b-41d4-a716-446655440000")
  let uv = @moondb.ToValue::to_value(u)
  assert_eq(decode(uv), Ok(u))
  assert_eq(decode(Text("550e8400-e29b-41d4-a716-446655440000")), Ok(u))
  assert_eq(decode(Blob(u.bytes())), Ok(u))
  let bad_u : Result[@moonuuid.Uuid, String] = decode(Text("bad-uuid"))
  assert_true(bad_u is Err(_))
}
