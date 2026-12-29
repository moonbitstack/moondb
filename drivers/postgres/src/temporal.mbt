// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// PostgreSQL binary temporal and numeric decoders.

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0" + n.to_string()
  } else {
    n.to_string()
  }
}

///|
fn pad4(n : Int32) -> String {
  pad_left(n.to_string(), 4)
}

///|
fn pad_left(s : String, width : Int32) -> String {
  let sb = StringBuilder()
  let mut fill = width - s.length()
  while fill > 0 {
    sb.write_char('0')
    fill -= 1
  }
  sb.write_string(s)
  sb.to_string()
}

///|
const PG_DATE_POS_INFINITY : Int64 = 2147483647L

///|
const PG_DATE_NEG_INFINITY : Int64 = -2147483648L

///|
const PG_TS_POS_INFINITY : Int64 = 9223372036854775807L

///|
const DAYS_TO_PG_EPOCH : Int64 = 10957L

///|
const MICROS_PER_DAY : Int64 = 86400000000L

///|
fn date_text(days_since_2000 : Int64) -> String {
  if days_since_2000 == PG_DATE_POS_INFINITY {
    return "infinity"
  }
  if days_since_2000 == PG_DATE_NEG_INFINITY {
    return "-infinity"
  }
  let (year, month, day) = civil_from_days(days_since_2000 + DAYS_TO_PG_EPOCH)
  let sb = StringBuilder()
  write_year(sb, year)
  sb.write_char('-')
  sb.write_string(pad2(month))
  sb.write_char('-')
  sb.write_string(pad2(day))
  if year <= 0 {
    sb.write_string(" BC")
  }
  sb.to_string()
}

///|
fn timestamp_text(micros_since_2000 : Int64) -> String {
  if micros_since_2000 == PG_TS_POS_INFINITY {
    return "infinity"
  }
  if micros_since_2000 == -PG_TS_POS_INFINITY - 1L {
    return "-infinity"
  }
  let (days, rest) = split_days(micros_since_2000)
  date_text(days) + "T" + time_of_day_text(rest)
}

///|
fn split_days(micros : Int64) -> (Int64, Int64) {
  let mut days = micros / MICROS_PER_DAY
  let mut rest = micros % MICROS_PER_DAY
  if rest < 0 {
    days -= 1
    rest += MICROS_PER_DAY
  }
  (days, rest)
}

///|
fn time_of_day_text(micros : Int64) -> String {
  let seconds = micros / 1000000L
  let fraction = micros % 1000000L
  let sb = StringBuilder()
  sb.write_string(pad2((seconds / 3600L).to_int()))
  sb.write_char(':')
  sb.write_string(pad2((seconds / 60L % 60L).to_int()))
  sb.write_char(':')
  sb.write_string(pad2((seconds % 60L).to_int()))
  if fraction != 0L {
    let text = pad_left(fraction.to_int().to_string(), 6)
    let mut end = text.length()
    while end > 0 && text[end - 1] == '0' {
      end -= 1
    }
    sb.write_char('.')
    sb.write_string(text[0:end].to_owned())
  }
  sb.to_string()
}

///|
fn zone_text(seconds_west : Int32) -> String {
  let east = -seconds_west
  let sb = StringBuilder()
  sb.write_char(if east < 0 { '-' } else { '+' })
  let magnitude = if east < 0 { -east } else { east }
  sb.write_string(pad2(magnitude / 3600))
  let rest = magnitude % 3600
  if rest != 0 {
    sb.write_char(':')
    sb.write_string(pad2(rest / 60))
  }
  sb.to_string()
}

///|
fn write_year(sb : StringBuilder, year : Int64) -> Unit {
  if year <= 0 {
    sb.write_string(pad_left((1L - year).to_int().to_string(), 4))
  } else {
    sb.write_string(pad_left(year.to_int().to_string(), 4))
  }
}

///|
fn civil_from_days(days : Int64) -> (Int64, Int32, Int32) {
  let z = days + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let year = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let day = (doy - (153L * mp + 2L) / 5L + 1L).to_int()
  let month = (if mp < 10L { mp + 3L } else { mp - 9L }).to_int()
  (if month <= 2 { year + 1L } else { year }, month, day)
}

///|
const NUMERIC_NAN : Int32 = 0xC000

///|
const NUMERIC_PINF : Int32 = 0xD000

///|
const NUMERIC_NINF : Int32 = 0xF000

///|
fn numeric_text(raw : Bytes) -> String raise DbError {
  guard raw.length() >= 8 else {
    raise @moondb.DbError::QueryError("protocol: short numeric")
  }
  let ndigits = binary_i16(raw)
  let weight = @fixed.read_i16(raw[:], at=2).unwrap_or(0)
  let sign = @fixed.read_u16(raw[:], at=4).unwrap_or(0)
  let dscale = @fixed.read_u16(raw[:], at=6).unwrap_or(0)
  if sign == NUMERIC_NAN {
    return "NaN"
  }
  if sign == NUMERIC_PINF {
    return "Infinity"
  }
  if sign == NUMERIC_NINF {
    return "-Infinity"
  }
  guard raw.length() >= 8 + ndigits * 2 else {
    raise @moondb.DbError::QueryError("protocol: short numeric digits")
  }
  let digits : Array[Int32] = []
  for i in 0..<ndigits {
    match @fixed.read_i16(raw[:], at=8 + i * 2) {
      Some(d) => digits.push(d)
      None =>
        raise @moondb.DbError::QueryError("protocol: short numeric digits")
    }
  }
  let sb = StringBuilder()
  if sign == 0x4000 && ndigits > 0 {
    sb.write_char('-')
  }
  if weight >= 0 {
    for e = weight; e >= 0; e = e - 1 {
      let index = weight - e
      let digit = if index >= 0 && index < ndigits { digits[index] } else { 0 }
      if e == weight {
        sb.write_string(digit.to_string())
      } else {
        sb.write_string(pad4(digit))
      }
    }
  } else {
    sb.write_char('0')
  }
  if dscale > 0 {
    let mut fraction = ""
    let groups = (dscale + 3) / 4
    for g in 1..<=groups {
      let index = weight + g
      let digit = if index >= 0 && index < ndigits { digits[index] } else { 0 }
      fraction = fraction + pad4(digit)
    }
    sb.write_char('.')
    sb.write_string(fraction[0:dscale].to_owned())
  }
  sb.to_string()
}
