// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Formatting helpers for RowBinary temporal/decimal/network/UUID types and
// the low-level RowBinary value encoder used by `ClickHouseBulkIngest`.

///|
/// The same bytes in the opposite order (little-endian <-> big-endian).
fn reversed(bytes : Bytes) -> Bytes {
  let buf = Buffer()
  for i = 0; i < bytes.length(); i = i + 1 {
    buf.write_byte(bytes[bytes.length() - 1 - i])
  }
  buf.to_bytes()
}

///|
/// Text when valid UTF-8, raw bytes otherwise (ClickHouse `String` is a byte string).
fn blob_or_text(raw : Bytes) -> @moondb.Value {
  let text = @utf8.decode(raw) catch { _ => return @moondb.Value::Blob(raw) }
  @moondb.Value::Text(text)
}

///|
/// The inside of `Prefix(...)`.
fn between(type_ : String, prefix : String) -> String {
  let inner = type_[prefix.length():].to_owned()
  if inner.has_suffix(")") {
    inner[:inner.length() - 1].to_owned()
  } else {
    inner
  }
}

///|
/// The first comma-separated argument of a type's parameter list.
fn first_arg(type_ : String) -> String {
  let open = type_.find("(")
  let inner = match open {
    Some(at) => type_[at + 1:type_.length() - 1].to_owned()
    None => ""
  }
  match inner.find(",") {
    Some(at) => inner[:at].to_owned().trim().to_owned()
    None => inner.trim().to_owned()
  }
}

///|
/// The last comma-separated argument of a type's parameter list.
fn last_arg(type_ : String) -> String {
  let open = type_.find("(")
  let inner = match open {
    Some(at) => type_[at + 1:type_.length() - 1].to_owned()
    None => ""
  }
  let mut last = 0
  for i = 0; i < inner.length(); i = i + 1 {
    if inner[i] == ',' {
      last = i + 1
    }
  }
  inner[last:].to_owned().trim().to_owned()
}

///|
/// Storage width in bytes for `Decimal(P, S)`.
fn decimal_width(precision : String) -> Int32 {
  match parse_int(precision, 0) {
    p if p <= 9 => 4
    p if p <= 18 => 8
    p if p <= 38 => 16
    _ => 32
  }
}

///|
fn parse_int(text : String, default : Int32) -> Int32 {
  @string.parse_int(text) catch {
    _ => default
  }
}

///|
/// Place a decimal point `scale` digits from the right of an integer digit string.
fn place_decimal(digits : String, scale : Int32, negative : Bool) -> String {
  let body = if scale <= 0 {
    digits
  } else {
    let padded = if digits.length() <= scale {
      "0".repeat(scale + 1 - digits.length()) + digits
    } else {
      digits
    }
    let cut = padded.length() - scale
    padded[:cut].to_owned() + "." + padded[cut:].to_owned()
  }
  if negative && body != "0" {
    "-" + body
  } else {
    body
  }
}

///|
/// Format a signed 64-bit decimal with `scale` fractional digits.
fn decimal_text(raw : Int64, scale : Int32) -> String {
  let negative = raw < 0L
  let digits = if raw == -9223372036854775808L {
    "9223372036854775808"
  } else if negative {
    (-raw).to_string()
  } else {
    raw.to_string()
  }
  place_decimal(digits, scale, negative)
}

///|
/// Format a signed 128-bit two's-complement decimal `(lo, hi)` exactly.
fn decimal128_text(lo : UInt64, hi : UInt64, scale : Int32) -> String {
  let negative = hi >> 63 != 0UL
  let (mag_lo, mag_hi) = if negative {
    let inv_lo = lo ^ 0xFFFFFFFFFFFFFFFFUL
    let inv_hi = hi ^ 0xFFFFFFFFFFFFFFFFUL
    let new_lo = inv_lo + 1UL
    let carry = if new_lo == 0UL { 1UL } else { 0UL }
    (new_lo, inv_hi + carry)
  } else {
    (lo, hi)
  }
  let mut cur_lo = mag_lo
  let mut cur_hi = mag_hi
  if cur_lo == 0UL && cur_hi == 0UL {
    return place_decimal("0", scale, false)
  }
  let rev_digits : Array[Byte] = []
  while cur_lo != 0UL || cur_hi != 0UL {
    // Divide 128-bit unsigned integer by 10 using two 64-bit steps.
    let (next_hi, rem_hi) = (cur_hi / 10UL, cur_hi % 10UL)
    let mid_hi = (rem_hi << 32) | (cur_lo >> 32)
    let q_hi = mid_hi / 10UL
    let rem_mid = mid_hi % 10UL
    let mid_lo = (rem_mid << 32) | (cur_lo & 0xFFFFFFFFUL)
    let q_lo = mid_lo / 10UL
    let rem = mid_lo % 10UL
    rev_digits.push((rem.to_int() + 48).to_byte())
    cur_hi = next_hi
    cur_lo = (q_hi << 32) | q_lo
  }
  let buf = Buffer()
  for i = rev_digits.length() - 1; i >= 0; i = i - 1 {
    buf.write_byte(rev_digits[i])
  }
  let digits = @utf8.decode(buf.to_bytes()) catch { _ => "0" }
  place_decimal(digits, scale, negative)
}

///|
/// Days since the Unix epoch as `YYYY-MM-DD`, by civil-from-days.
fn civil_date(days : Int32) -> String {
  let z = days.to_int64() + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let mut year = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let day = doy - (153L * mp + 2L) / 5L + 1L
  let month = if mp < 10L { mp + 3L } else { mp - 9L }
  if month <= 2L {
    year = year + 1L
  }
  pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2)
}

///|
/// Seconds/ticks since Unix epoch as `YYYY-MM-DDTHH:MM:SS[.fraction]+00`.
fn datetime_text(ticks : Int64, scale : Int32) -> String {
  let per_second = if scale <= 0 { 1L } else { pow10(scale) }
  let seconds = floor_div(ticks, per_second)
  let fraction = ticks - seconds * per_second
  let days = floor_div(seconds, 86400L)
  let rest = seconds - days * 86400L
  let date = civil_date(days.to_int())
  let hour = rest / 3600L
  let minute = (rest - hour * 3600L) / 60L
  let second = rest - hour * 3600L - minute * 60L
  let mut text = date +
    "T" +
    pad(hour, 2) +
    ":" +
    pad(minute, 2) +
    ":" +
    pad(second, 2)
  if scale > 0 {
    text = text + "." + pad(fraction, scale)
  }
  text + "+00"
}

///|
fn pow10(exponent : Int32) -> Int64 {
  let mut value = 1L
  for step = 0; step < exponent; step = step + 1 {
    value = value * 10L
  }
  value
}

///|
fn floor_div(value : Int64, by : Int64) -> Int64 {
  if value >= 0L {
    value / by
  } else {
    (value - (by - 1L)) / by
  }
}

///|
fn pad(value : Int64, width : Int32) -> String {
  let text = value.to_string()
  let mut out = text
  for step = 0; step < width - text.length(); step = step + 1 {
    out = "0" + out
  }
  out
}

///|
fn ipv4_text(bits : Int32) -> String {
  (bits & 0xFF).to_string() +
  "." +
  ((bits >> 8) & 0xFF).to_string() +
  "." +
  ((bits >> 16) & 0xFF).to_string() +
  "." +
  ((bits >> 24) & 0xFF).to_string()
}

///|
fn ipv6_text(raw : Bytes) -> String {
  let buf = Buffer()
  for i = 0; i < 8; i = i + 1 {
    if i > 0 {
      put(buf, ":")
    }
    let group = raw[i * 2].to_int() * 256 + raw[i * 2 + 1].to_int()
    put(buf, hex4(group))
  }
  @utf8.decode(buf.to_bytes()) catch {
    _ => ""
  }
}

///|
fn hex4(value : Int32) -> String {
  let digits = "0123456789abcdef"
  "" +
  digits[(value >> 12) & 0xF].to_string() +
  digits[(value >> 8) & 0xF].to_string() +
  digits[(value >> 4) & 0xF].to_string() +
  digits[value & 0xF].to_string()
}

///|
/// ClickHouse stores a UUID as two 64-bit halves in little-endian order.
fn uuid_bytes(raw : Bytes) -> Bytes {
  let out = Buffer()
  for i = 0; i < 8; i = i + 1 {
    out.write_byte(raw[7 - i])
  }
  for i = 0; i < 8; i = i + 1 {
    out.write_byte(raw[15 - i])
  }
  out.to_bytes()
}

///|
fn encode_varint(buf : Buffer, value : Int64) -> Unit {
  let mut v = value.reinterpret_as_uint64()
  for ;; {
    let low = (v & 0x7FUL).to_int()
    v = v >> 7
    if v == 0UL {
      buf.write_byte(low.to_byte())
      return
    }
    buf.write_byte((low | 0x80).to_byte())
  }
}

///|
fn encode_le(buf : Buffer, value : Int64, width : Int32) -> Unit {
  for i = 0; i < width; i = i + 1 {
    buf.write_byte(((value >> (i * 8)) & 0xFFL).to_int().to_byte())
  }
}

///|
fn encode_bytes(buf : Buffer, raw : Bytes) -> Unit {
  encode_varint(buf, raw.length().to_int64())
  buf.write_bytesview(raw)
}

///|
fn encode_string(buf : Buffer, text : String) -> Unit {
  encode_bytes(buf, @utf8.encode(text))
}

///|
fn encode_f32_le(buf : Buffer, v : Float) -> Unit {
  let bits = v.reinterpret_as_int().to_int64()
  encode_le(buf, bits, 4)
}

///|
fn encode_f64_le(buf : Buffer, v : Double) -> Unit {
  let bits = v.reinterpret_as_int64()
  encode_le(buf, bits, 8)
}

///|
/// Encode a single `@moondb.Value` into ClickHouse `RowBinary` format.
fn encode_row_binary(
  buf : Buffer,
  value : @moondb.Value,
) -> Unit raise @moondb.DbError {
  match value {
    Null => buf.write_byte(b'\x01')
    Bool(b) => buf.write_byte(if b { b'\x01' } else { b'\x00' })
    Int(i) => encode_le(buf, i.to_int64(), 4)
    Int64(i) => encode_le(buf, i, 8)
    Float(f) => encode_f32_le(buf, f)
    Double(d) => encode_f64_le(buf, d)
    Text(s) | Time(s) | Numeric(s) | Json(s) => encode_string(buf, s)
    Blob(raw) => encode_bytes(buf, raw)
    Uuid(raw) => {
      if raw.length() != 16 {
        raise @moondb.DbError::TypeError(
          "UUID must be 16 bytes, got " + raw.length().to_string(),
        )
      }
      buf.write_bytesview(uuid_bytes(raw))
    }
    Array(items) => {
      encode_varint(buf, items.length().to_int64())
      for item in items {
        encode_row_binary(buf, item)
      }
    }
    Vector(xs) => {
      encode_varint(buf, xs.length().to_int64())
      for i = 0; i < xs.length(); i = i + 1 {
        encode_f32_le(buf, xs[i])
      }
    }
  }
}
