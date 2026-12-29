// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Percent-encode a `SQLCommenter` key or value and neutralize comment
/// delimiters so user-supplied values can never close `/*...*/` early.
pub fn sanitize_comment_value(s : String) -> String {
  let sb = StringBuilder()
  let hex : Array[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'D', 'E', 'F',
  ]
  for i in 0..<s.length() {
    let c = s[i].to_int()
    let unreserved = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 45 ||
      c == 46 ||
      c == 95 ||
      c == 126
    if unreserved {
      sb.write_char(c.unsafe_to_char())
    } else if c < 256 {
      sb.write_char('%')
      sb.write_char(hex[c / 16 % 16])
      sb.write_char(hex[c % 16])
    } else {
      // Encode BMP code units deterministically as %uXXXX
      sb.write_string("%u")
      sb.write_char(hex[c / 4096 % 16])
      sb.write_char(hex[c / 256 % 16])
      sb.write_char(hex[c / 16 % 16])
      sb.write_char(hex[c % 16])
    }
  }
  sb.to_string()
}

///|
/// Append a deterministic Google `SQLCommenter` block comment to `sql`.
///
/// Keys are sorted lexicographically, keys and values are percent-encoded,
/// single quotes wrap each value, and `*/` / `/*` sequences are impossible
/// inside encoded segments because `*` and `/` are always escaped.
pub fn append_sql_comment(
  sql : String,
  pairs : Array[(String, String)],
) -> String {
  if pairs.is_empty() {
    return sql
  }
  let sorted = pairs.copy()
  sorted.sort_by(fn(a, b) { a.0.compare(b.0) })
  let sb = StringBuilder()
  sb.write_string(sql)
  sb.write_string(" /*")
  let mut written = 0
  for pair in sorted {
    if pair.0.is_empty() {
      continue
    }
    if written > 0 {
      sb.write_char(',')
    }
    sb.write_string(sanitize_comment_value(pair.0))
    sb.write_string("='")
    sb.write_string(sanitize_comment_value(pair.1))
    sb.write_char('\'')
    written += 1
  }
  if written == 0 {
    return sql
  }
  sb.write_string("*/")
  sb.to_string()
}
