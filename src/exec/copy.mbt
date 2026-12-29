// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Tabular bulk-transfer format supported by `CopyOptions`.
#derive(Eq, Debug)
pub(all) enum CopyFormat {
  Csv
  Tsv
}

///|
pub extend CopyFormat with Eq::{equal, not_equal}

///|
pub extend CopyFormat with Debug::{to_repr}

///|
/// Options controlling bulk COPY text encoding and decoding via `mooncsv`.
#derive(Eq, Debug)
pub(all) struct CopyOptions {
  format : CopyFormat
  header : Bool
  null_marker : String
  quote : Byte
  delimiter : Byte?
  max_row_bytes : Int32
}

///|
pub extend CopyOptions with Eq::{equal, not_equal}

///|
pub extend CopyOptions with Debug::{to_repr}

///|
pub fn CopyOptions::csv(
  header~ : Bool = true,
  null_marker~ : String = "",
  max_row_bytes~ : Int32 = 0,
) -> CopyOptions {
  {
    format: Csv,
    header,
    null_marker,
    quote: b'"',
    delimiter: None,
    max_row_bytes,
  }
}

///|
pub fn CopyOptions::tsv(
  header~ : Bool = false,
  null_marker~ : String = "\\N",
  max_row_bytes~ : Int32 = 0,
) -> CopyOptions {
  {
    format: Tsv,
    header,
    null_marker,
    quote: b'"',
    delimiter: None,
    max_row_bytes,
  }
}

///|
pub fn CopyOptions::to_dialect(
  self : CopyOptions,
) -> @mooncsv.Dialect raise @spec.DbError {
  let base = match self.format {
    Csv => @mooncsv.Dialect::csv()
    Tsv => @mooncsv.Dialect::tsv()
  }
  let patch : @mooncsv.DialectPatch = {
    ..@mooncsv.DialectPatch::empty(),
    has_header: Some(self.header),
    quote: Some(self.quote),
    delimiter: self.delimiter,
  }
  base.merge(patch) catch {
    e => raise @spec.QueryError("copy dialect error: \{e}")
  }
}

///|
fn value_to_copy_cell(v : @spec.Value, null_marker : String) -> String {
  match v {
    Null => null_marker
    Bool(b) => if b { "true" } else { "false" }
    Int(n) => n.to_string()
    Int64(n) => n.to_string()
    Float(f) => f.to_string()
    Double(d) => d.to_string()
    Text(s) | Time(s) | Numeric(s) | Json(s) => s
    Blob(b) | Uuid(b) => @spec.bytes_to_hex(b)
    Array(_) | Vector(_) => v.json_text()
  }
}

///|
fn field_to_copy_value(field : String, null_marker : String) -> @spec.Value {
  if field == null_marker {
    Null
  } else {
    Text(field)
  }
}

///|
fn resolve_columns(
  explicit : Array[String],
  width : Int32,
) -> Array[String] raise @spec.DbError {
  if explicit.is_empty() {
    let out : Array[String] = []
    for i in 0..<width {
      out.push("col_" + i.to_string())
    }
    out
  } else if explicit.length() != width {
    raise @spec.QueryError(
      "copy column count mismatch: expected " +
      explicit.length().to_string() +
      ", got " +
      width.to_string(),
    )
  } else {
    explicit
  }
}

///|
fn record_to_row(
  fields : ArrayView[String],
  columns : Array[String],
  null_marker : String,
) -> @spec.Row raise @spec.DbError {
  let cols = resolve_columns(columns, fields.length())
  let values : Array[@spec.Value] = []
  for f in fields {
    values.push(field_to_copy_value(f, null_marker))
  }
  { columns: cols, values, }
}

///|
fn check_row_limit(
  row : @spec.Row,
  max_row_bytes : Int32,
) -> Unit raise @spec.DbError {
  if max_row_bytes <= 0 {
    return
  }
  let mut total = 0
  for v in row.values {
    match v {
      Text(s) | Time(s) | Numeric(s) | Json(s) => total += s.length()
      Blob(b) | Uuid(b) => total += b.length()
      _ => ()
    }
    if total > max_row_bytes {
      raise @spec.Server({
        kind: @spec.Operational,
        sqlstate: Some("54000"),
        code: None,
        message: "copy row exceeded max_row_bytes (" +
        max_row_bytes.to_string() +
        ")",
        detail: None,
        hint: None,
        severity: Some("ERROR"),
      })
    }
  }
}

///|
pub fn copy_encode_rows(
  columns : Array[String],
  rows : ArrayView[@spec.Row],
  options~ : CopyOptions = CopyOptions::csv(),
) -> String raise @spec.DbError {
  let dialect = options.to_dialect()
  let writer = @mooncsv.Writer::new(dialect~) catch {
    e => raise @spec.QueryError("copy writer error: \{e}")
  }
  if options.header {
    writer.write_fields(columns[:]) catch {
      e => raise @spec.QueryError("copy header error: \{e}")
    }
  }
  for row in rows {
    if row.values.length() != columns.length() {
      raise @spec.QueryError(
        "copy row width mismatch: expected " +
        columns.length().to_string() +
        ", got " +
        row.values.length().to_string(),
      )
    }
    let cells = row.values.map(v => value_to_copy_cell(v, options.null_marker))
    writer.write_fields(cells[:]) catch {
      e => raise @spec.QueryError("copy row error: \{e}")
    }
  }
  writer.to_string() catch {
    e => raise @spec.QueryError("copy encode error: \{e}")
  }
}

///|
pub fn copy_decode_rows(
  input : StringView,
  columns~ : Array[String] = [],
  options~ : CopyOptions = CopyOptions::csv(),
) -> Array[@spec.Row] raise @spec.DbError {
  let dialect = options.to_dialect()
  let (hdr, records) = @mooncsv.parse_string(input, dialect~) catch {
    e => raise @spec.QueryError("copy parse error: \{e}")
  }
  let cols = match hdr {
    Some(h) => h.fields().to_owned()
    None => columns
  }
  let out : Array[@spec.Row] = []
  for rec in records {
    let row = record_to_row(rec.fields(), cols, options.null_marker)
    check_row_limit(row, options.max_row_bytes)
    out.push(row)
  }
  out
}

///|
/// Incremental byte-chunk COPY decoder with streaming `max_row_bytes` guard.
struct CopyStreamDecoder {
  reader : @mooncsv.StreamReader
  mut cols : Array[String]
  has_header : Bool
  null_marker : String
  max_row_bytes : Int32
  mut header_consumed : Bool
}

///|
pub fn CopyStreamDecoder::new(
  columns~ : Array[String] = [],
  options~ : CopyOptions = CopyOptions::csv(),
) -> CopyStreamDecoder raise @spec.DbError {
  let dialect = options.to_dialect()
  let reader = @mooncsv.StreamReader::new(dialect~) catch {
    e => raise @spec.QueryError("copy stream error: \{e}")
  }
  {
    reader,
    cols: columns,
    has_header: options.header,
    null_marker: options.null_marker,
    max_row_bytes: options.max_row_bytes,
    header_consumed: false,
  }
}

///|
pub fn CopyStreamDecoder::columns(self : CopyStreamDecoder) -> Array[String] {
  self.cols
}

///|
fn CopyStreamDecoder::sync_headers(
  self : CopyStreamDecoder,
) -> Unit raise @spec.DbError {
  if self.has_header && !self.header_consumed {
    if self.reader.headers() is Some(hdr) {
      let srec = hdr.to_string_record() catch {
        e => raise @spec.QueryError("copy utf8 error: \{e}")
      }
      self.cols = srec.fields().to_owned()
      self.header_consumed = true
    }
  }
}

///|
fn CopyStreamDecoder::consume_record(
  self : CopyStreamDecoder,
  rec : @mooncsv.ByteRecord,
) -> @spec.Row raise @spec.DbError {
  let srec = rec.to_string_record() catch {
    e => raise @spec.QueryError("copy utf8 error: \{e}")
  }
  let row = record_to_row(srec.fields(), self.cols, self.null_marker)
  check_row_limit(row, self.max_row_bytes)
  row
}

///|
pub fn CopyStreamDecoder::push(
  self : CopyStreamDecoder,
  chunk : BytesView,
) -> Array[@spec.Row] raise @spec.DbError {
  if self.max_row_bytes > 0 && chunk.length() > self.max_row_bytes {
    raise @spec.Server({
      kind: @spec.Operational,
      sqlstate: Some("54000"),
      code: None,
      message: "copy chunk exceeded max_row_bytes (" +
      self.max_row_bytes.to_string() +
      ")",
      detail: None,
      hint: None,
      severity: Some("ERROR"),
    })
  }
  let recs = self.reader.push(chunk) catch {
    e => raise @spec.QueryError("copy stream parse error: \{e}")
  }
  self.sync_headers()
  let out : Array[@spec.Row] = []
  for rec in recs {
    out.push(self.consume_record(rec))
  }
  out
}

///|
pub fn CopyStreamDecoder::finish(
  self : CopyStreamDecoder,
) -> Array[@spec.Row] raise @spec.DbError {
  let last = self.reader.finish() catch {
    e => raise @spec.QueryError("copy stream finish error: \{e}")
  }
  self.sync_headers()
  match last {
    Some(rec) => [self.consume_record(rec)]
    None => []
  }
}
