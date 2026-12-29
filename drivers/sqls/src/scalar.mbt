// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Low-level scalar decoders shared by TDS column reading: signed integer extensions,
// 3-byte date counters, UTF-16/UTF-8 text helpers, little-endian float decoding, and
// exact base-10 formatting for arbitrary-precision DECIMAL/NUMERIC magnitudes.

///|
fn sign8(v : Int32) -> Int32 {
  if v >= 0x80 {
    v - 0x100
  } else {
    v
  }
}

///|
fn sign16(v : Int32) -> Int32 {
  if v >= 0x8000 {
    v - 0x10000
  } else {
    v
  }
}

///|
/// Three little-endian bytes as a non-negative integer — how `date` counts days.
fn int3(bytes : Bytes) -> Int32 {
  bytes[0].to_int() | (bytes[1].to_int() << 8) | (bytes[2].to_int() << 16)
}

///|
fn decode_utf16(bytes : Bytes) -> String {
  @utf16.decode(bytes) catch {
    _ => ""
  }
}

///|
fn decode_lossy(bytes : Bytes) -> String {
  @utf8.decode(bytes) catch {
    _ => ""
  }
}

///|
/// The same bytes in the opposite order: TDS writes numbers little-endian, and the
/// fixed-width readers take network order.
fn reversed(bytes : Bytes) -> Bytes {
  let out = Buffer()
  for i = bytes.length() - 1; i >= 0; i = i - 1 {
    out.write_byte(bytes[i])
  }
  out.to_bytes()
}

///|
fn f32_of(bytes : Bytes) -> Float {
  match @fixed.read_f32(reversed(bytes)[:]) {
    Some(value) => value
    None => 0.0
  }
}

///|
fn f64_of(bytes : Bytes) -> Double {
  match @fixed.read_f64(reversed(bytes)[:]) {
    Some(value) => value
    None => 0.0
  }
}

///|
/// A `DECIMAL`'s sign, magnitude and scale as the digit text moondb carries. The magnitude
/// is converted by repeated division, digit by digit: a double would round a 38-digit
/// value, and the whole point of `Numeric` is that it does not.
fn decimal_text(sign : Int32, magnitude : Bytes, scale : Int32) -> String {
  let digits : Array[Int32] = []
  if magnitude.length() > 0 {
    let work = Array::make(magnitude.length(), 0)
    for i = 0; i < magnitude.length(); i = i + 1 {
      work[i] = magnitude[i].to_int()
    }
    for ;; {
      let mut remainder = 0
      for i = magnitude.length() - 1; i >= 0; i = i - 1 {
        let current = (remainder << 8) | work[i]
        work[i] = current / 10
        remainder = current % 10
      }
      digits.push(remainder)
      let mut zero = true
      for i = 0; i < magnitude.length(); i = i + 1 {
        if work[i] != 0 {
          zero = false
        }
      }
      if zero {
        break
      }
    }
  }
  if digits.length() == 0 {
    digits.push(0)
  }
  let text = Buffer()
  for i = digits.length() - 1; i >= 0; i = i - 1 {
    text.write_byte((b'0'.to_int() + digits[i]).to_byte())
  }
  let raw = decode_lossy(text.to_bytes())
  let body = if scale == 0 {
    raw
  } else if raw.length() <= scale {
    let zeroes = Buffer()
    for i = 0; i < scale - raw.length(); i = i + 1 {
      zeroes.write_byte(b'0')
    }
    "0." + decode_lossy(zeroes.to_bytes()) + raw
  } else {
    raw[:raw.length() - scale].to_owned() +
    "." +
    raw[raw.length() - scale:].to_owned()
  }
  if sign == 0 {
    body
  } else {
    "-" + body
  }
}
