// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Column metadata and cell decoding: the part of TDS that knows an `int4` is four
// little-endian bytes while an `nvarchar` counts characters and a `decimal` carries its
// scale beside its digits.
//
// Type ids are written as literals rather than named constants: TDS dispatches on the
// byte, and a table of constants only moves the numbers one indirection away.

///|
/// One column of a result, as `COLMETADATA` described it.
priv struct Column {
  name : String
  ty : Int32
  scale : Int32
  /// The declared maximum length of a variable-length column, or 0. `0xFFFF` means `(max)`,
  /// which is the one case where a value is a `PLP` run rather than a length and its bytes.
  maxlen : Int32
}

///|
fn type_name(ty : Int32) -> String {
  if ty == 0x30 {
    "tinyint"
  } else if ty == 0x34 {
    "smallint"
  } else if ty == 0x38 {
    "int"
  } else if ty == 0x7F {
    "bigint"
  } else if ty == 0x26 {
    "intn"
  } else if ty == 0x32 {
    "bit"
  } else if ty == 0x68 {
    "bitn"
  } else if ty == 0x3B {
    "real"
  } else if ty == 0x3E {
    "float"
  } else if ty == 0x6D {
    "floatn"
  } else if ty == 0x3D {
    "datetime"
  } else if ty == 0x6F {
    "smalldatetime"
  } else if ty == 0x6A {
    "decimal"
  } else if ty == 0x6C {
    "numeric"
  } else if ty == 0x24 {
    "uniqueidentifier"
  } else if ty == 0x28 {
    "date"
  } else if ty == 0x29 {
    "time"
  } else if ty == 0x2A {
    "datetime2"
  } else if ty == 0x2B {
    "datetimeoffset"
  } else if ty == 0xA5 {
    "varbinary"
  } else if ty == 0xAD {
    "binary"
  } else if ty == 0xA7 {
    "varchar"
  } else if ty == 0xAF {
    "char"
  } else if ty == 0xE7 {
    "nvarchar"
  } else if ty == 0xEF {
    "nchar"
  } else {
    "type 0x" + ty.to_string()
  }
}

///|
/// Read one column's metadata, the type-specific part included.
fn read_column(c : Cursor) -> Column raise @moondb.DbError {
  c.u32le() |> ignore // user type
  c.u16le() |> ignore // flags
  let ty = c.u8()
  let mut scale = 0
  let mut maxlen = 0
  if ty == 0x30 ||
    ty == 0x32 ||
    ty == 0x34 ||
    ty == 0x38 ||
    ty == 0x3B ||
    ty == 0x7F ||
    ty == 0x3E ||
    ty == 0x3D {
    ()
  } else if ty == 0x26 ||
    ty == 0x68 ||
    ty == 0x6D ||
    ty == 0x6F ||
    ty == 0x6A ||
    ty == 0x6C ||
    ty == 0x24 {
    c.u8() |> ignore
    if ty == 0x6A || ty == 0x6C {
      c.u8() |> ignore
      scale = c.u8()
    }
  } else if ty == 0x28 {
    ()
  } else if ty == 0x29 || ty == 0x2A || ty == 0x2B {
    scale = c.u8()
  } else if ty == 0xA5 || ty == 0xAD || ty == 0xA7 || ty == 0xAF {
    maxlen = c.u16le()
    if ty == 0xA7 || ty == 0xAF {
      c.skip(5) // collation
    }
  } else if ty == 0xE7 || ty == 0xEF {
    maxlen = c.u16le()
    c.skip(5) // collation
  } else {
    raise @moondb.DbError::Server({
      kind: @moondb.ErrorKind::NotSupported,
      sqlstate: None,
      code: None,
      message: "moonsqls does not read " + type_name(ty) + " columns yet",
      detail: None,
      hint: None,
      severity: None,
    })
  }
  let chars = c.u8()
  let name = c.ucs2(chars)
  { name, ty, scale, maxlen, }
}

///|
/// A `PLP` value — how `varchar(max)`, `nvarchar(max)` and `varbinary(max)` travel: a
/// total length and a run of chunks, terminated by a zero-length chunk.
fn read_plp(c : Cursor) -> Bytes? raise @moondb.DbError {
  // The total length is advisory; a client may be told the real one or "unknown". All ones
  // is the other thing it can be: `NULL`.
  let total = c.u64le()
  if total == -1L {
    return None
  }
  let out = Buffer()
  for ;; {
    let size = c.u32le()
    if size == 0 {
      break
    }
    out.write_bytesview(c.take(size))
  }
  Some(out.to_bytes())
}

///|
/// One cell, by its column's type. The fixed-width types carry their width in the type
/// itself; the nullable ones carry a length byte whose zero is `NULL`.
fn read_value(c : Cursor, col : Column) -> @moondb.Value raise @moondb.DbError {
  let ty = col.ty
  if ty == 0x30 {
    return @moondb.Value::Int(c.u8())
  }
  if ty == 0x34 {
    return @moondb.Value::Int(sign16(c.u16le()))
  }
  if ty == 0x38 {
    return @moondb.Value::Int(c.u32le())
  }
  if ty == 0x7F {
    return @moondb.Value::Int64(c.u64le())
  }
  if ty == 0x26 {
    let n = c.u8()
    if n == 0 {
      return @moondb.Value::Null
    } else if n == 1 {
      return @moondb.Value::Int(sign8(c.u8()))
    } else if n == 2 {
      return @moondb.Value::Int(sign16(c.u16le()))
    } else if n == 4 {
      return @moondb.Value::Int(c.u32le())
    } else if n == 8 {
      return @moondb.Value::Int64(c.u64le())
    } else {
      raise @moondb.DbError::QueryError(
        "tds: an int of " + n.to_string() + " bytes",
      )
    }
  }
  if ty == 0x32 {
    return @moondb.Value::Bool(c.u8() != 0)
  }
  if ty == 0x68 {
    let n = c.u8()
    if n == 0 {
      return @moondb.Value::Null
    }
    return @moondb.Value::Bool(c.u8() != 0)
  }
  if ty == 0x3B {
    return @moondb.Value::Float(f32_of(c.take(4)))
  }
  if ty == 0x3E {
    return @moondb.Value::Double(f64_of(c.take(8)))
  }
  if ty == 0x6D {
    let n = c.u8()
    if n == 0 {
      return @moondb.Value::Null
    } else if n == 4 {
      return @moondb.Value::Float(f32_of(c.take(4)))
    } else if n == 8 {
      return @moondb.Value::Double(f64_of(c.take(8)))
    } else {
      raise @moondb.DbError::QueryError(
        "tds: a float of " + n.to_string() + " bytes",
      )
    }
  }
  // Whether a value is a `PLP` run is a property of the column, not of the value.
  if ty == 0xE7 || ty == 0xEF {
    if col.maxlen == 0xFFFF {
      return match read_plp(c) {
        Some(bytes) => @moondb.Value::Text(decode_utf16(bytes))
        None => @moondb.Value::Null
      }
    }
    let bytes = c.u16le()
    if bytes == 0xFFFF {
      return @moondb.Value::Null
    }
    return @moondb.Value::Text(decode_utf16(c.take(bytes)))
  }
  if ty == 0xA7 || ty == 0xAF {
    if col.maxlen == 0xFFFF {
      return match read_plp(c) {
        Some(bytes) => @moondb.Value::Text(decode_lossy(bytes))
        None => @moondb.Value::Null
      }
    }
    let n = c.u16le()
    if n == 0xFFFF {
      return @moondb.Value::Null
    }
    return @moondb.Value::Text(decode_lossy(c.take(n)))
  }
  if ty == 0xA5 || ty == 0xAD {
    if col.maxlen == 0xFFFF {
      return match read_plp(c) {
        Some(bytes) => @moondb.Value::Blob(bytes)
        None => @moondb.Value::Null
      }
    }
    let n = c.u16le()
    if n == 0xFFFF {
      return @moondb.Value::Null
    }
    return @moondb.Value::Blob(c.take(n))
  }
  if ty == 0x24 {
    let n = c.u8()
    if n == 0 {
      return @moondb.Value::Null
    }
    return @moondb.Value::Uuid(c.take(16))
  }
  if ty == 0x6A || ty == 0x6C {
    let n = c.u8()
    if n == 0 {
      return @moondb.Value::Null
    }
    let sign = c.u8()
    return @moondb.Value::Numeric(decimal_text(sign, c.take(n - 1), col.scale))
  }
  if ty == 0x28 {
    return @moondb.Value::Time(civil_text(int3(c.take(3))))
  }
  if ty == 0x29 {
    let size = if col.scale <= 2 { 3 } else if col.scale <= 4 { 4 } else { 5 }
    return @moondb.Value::Time(time_text(c.take(size), col.scale))
  }
  if ty == 0x2A {
    let time_size = if col.scale <= 2 {
      3
    } else if col.scale <= 4 {
      4
    } else {
      5
    }
    let time = c.take(time_size)
    let date = c.take(3)
    return @moondb.Value::Time(
      civil_text(int3(date)) + " " + time_text(time, col.scale),
    )
  }
  if ty == 0x2B {
    let time_size = if col.scale <= 2 {
      3
    } else if col.scale <= 4 {
      4
    } else {
      5
    }
    let time = c.take(time_size)
    let date = c.take(3)
    let offset = sign16(c.u16le())
    return @moondb.Value::Time(
      datetimeoffset_text(date, time, col.scale, offset),
    )
  }
  if ty == 0x3D {
    let days = c.take(4)
    let ticks = c.take(4)
    return @moondb.Value::Time(datetime_text(days, ticks))
  }
  if ty == 0x6F {
    let n = c.u8()
    if n == 0 {
      return @moondb.Value::Null
    } else if n == 4 {
      return @moondb.Value::Time(datetime4_text(c.take(2), c.take(2)))
    } else if n == 8 {
      return @moondb.Value::Time(datetime_text(c.take(4), c.take(4)))
    } else {
      raise @moondb.DbError::QueryError(
        "tds: a datetime of " + n.to_string() + " bytes",
      )
    }
  }
  raise @moondb.DbError::Server({
    kind: @moondb.ErrorKind::NotSupported,
    sqlstate: None,
    code: None,
    message: "moonsqls does not read " + type_name(ty) + " values yet",
    detail: None,
    hint: None,
    severity: None,
  })
}
