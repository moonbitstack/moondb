// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Calendar and time formatters for MS-TDS temporal column types: `date`, `time`,
// `datetime`, `smalldatetime`, `datetime2`, and `datetimeoffset`.

///|
/// Days since 0001-01-01 as `YYYY-MM-DD`, by the civil-from-days algorithm (Hinnant).
/// Hinnant's formula expects days since 1970-01-01 (day 719162 from 0001-01-01), so
/// `z = (days - 719162) + 719468 = days + 306`.
fn civil_text(days : Int32) -> String {
  let z = days + 306
  let era = if z >= 0 { z / 146097 } else { (z - 146096) / 146097 }
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = if mp < 10 { mp + 3 } else { mp - 9 }
  let year = if m <= 2 { y + 1 } else { y }
  pad(year, 4) + "-" + pad(m, 2) + "-" + pad(d, 2)
}

///|
fn pad(value : Int32, width : Int32) -> String {
  let text = value.to_string()
  let out = Buffer()
  for i = 0; i < width - text.length(); i = i + 1 {
    out.write_byte(b'0')
  }
  out.write_bytesview(@utf8.encode(text))
  decode_lossy(out.to_bytes())
}

///|
fn time_text(bytes : Bytes, scale : Int32) -> String {
  let mut units = 0L
  for i = bytes.length() - 1; i >= 0; i = i - 1 {
    units = (units << 8) | bytes[i].to_int64()
  }
  let divisor = pow10(scale)
  let seconds = units / divisor
  let fraction = units % divisor
  let head = pad((seconds / 3600L).to_int(), 2) +
    ":" +
    pad((seconds % 3600L / 60L).to_int(), 2) +
    ":" +
    pad((seconds % 60L).to_int(), 2)
  if scale == 0 {
    head
  } else {
    head + "." + pad(fraction.to_int(), scale)
  }
}

///|
fn pow10(n : Int32) -> Int64 {
  let mut value = 1L
  for i = 0; i < n; i = i + 1 {
    value = value * 10L
  }
  value
}

///|
/// The legacy `DATETIME`: days since 1900-01-01 and 1/300-second ticks.
fn datetime_text(days : Bytes, ticks : Bytes) -> String {
  let d = days[0].to_int() |
    (days[1].to_int() << 8) |
    (days[2].to_int() << 16) |
    (days[3].to_int() << 24)
  let t = ticks[0].to_int() |
    (ticks[1].to_int() << 8) |
    (ticks[2].to_int() << 16) |
    (ticks[3].to_int() << 24)
  let seconds = (t / 300).to_int64()
  let millis = (t % 300).to_int64() * 1000L / 300L
  civil_text(d + 693595) +
  " " +
  pad((seconds / 3600L).to_int(), 2) +
  ":" +
  pad((seconds % 3600L / 60L).to_int(), 2) +
  ":" +
  pad((seconds % 60L).to_int(), 2) +
  "." +
  pad(millis.to_int(), 3)
}

///|
/// `SMALLDATETIME`: days since 1900-01-01 and minutes past midnight.
fn datetime4_text(days : Bytes, minutes : Bytes) -> String {
  let d = days[0].to_int() | (days[1].to_int() << 8)
  let m = minutes[0].to_int() | (minutes[1].to_int() << 8)
  civil_text(d + 693595) +
  " " +
  pad(m / 60, 2) +
  ":" +
  pad(m % 60, 2) +
  ":00.000"
}

///|
/// `DATETIMEOFFSET`: `time` + `date` (UTC instant) followed by signed offset minutes.
fn datetimeoffset_text(
  date_bytes : Bytes,
  time_bytes : Bytes,
  scale : Int32,
  offset_minutes : Int32,
) -> String {
  let sign = if offset_minutes < 0 { "-" } else { "+" }
  let abs_min = if offset_minutes < 0 {
    -offset_minutes
  } else {
    offset_minutes
  }
  let off_h = abs_min / 60
  let off_m = abs_min % 60
  civil_text(int3(date_bytes)) +
  " " +
  time_text(time_bytes, scale) +
  sign +
  pad(off_h, 2) +
  ":" +
  pad(off_m, 2)
}
