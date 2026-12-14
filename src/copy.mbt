// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Tabular bulk-transfer format supported by [`CopyOptions`].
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
}

///|
pub extend CopyOptions with Eq::{equal, not_equal}

///|
pub extend CopyOptions with Debug::{to_repr}

///|
/// Standard RFC 4180 CSV bulk options (header enabled, empty string for NULL).
pub fn CopyOptions::csv(
  header~ : Bool = true,
  null_marker~ : String = "",
) -> CopyOptions {
  { format: Csv, header, null_marker, quote: b'"', delimiter: None, }
}

///|
/// Tab-separated bulk options (no header by default, `\\N` for NULL).
pub fn CopyOptions::tsv(
  header~ : Bool = false,
  null_marker~ : String = "\\N",
) -> CopyOptions {
  { format: Tsv, header, null_marker, quote: b'"', delimiter: None, }
}

///|
/// Convert these COPY options into a validated `@mooncsv.Dialect`.
pub fn CopyOptions::to_dialect(
  self : CopyOptions,
) -> @mooncsv.Dialect raise DbError {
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
    e => raise QueryError("copy dialect error: \{e}")
  }
}

///|
fn value_to_copy_cell(v : Value, null_marker : String) -> String {
  match v {
    Null => null_marker
    Bool(b) => if b { "true" } else { "false" }
    Int(n) => n.to_string()
    Int64(n) => n.to_string()
    Double(d) => d.to_string()
    Text(s) | Time(s) | Numeric(s) | Json(s) => s
    Blob(b) | Uuid(b) => bytes_to_hex(b)
    Array(_) => v.json_text()
  }
}

///|
fn field_to_copy_value(field : String, null_marker : String) -> Value {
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
) -> Array[String] raise DbError {
  if explicit.is_empty() {
    let out : Array[String] = []
    for i in 0..<width {
      out.push("col_" + i.to_string())
    }
    out
  } else if explicit.length() != width {
    raise QueryError(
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
) -> Row raise DbError {
  let cols = resolve_columns(columns, fields.length())
  let values : Array[Value] = []
  for f in fields {
    values.push(field_to_copy_value(f, null_marker))
  }
  { columns: cols, values, }
}

///|
/// Encode `rows` with `columns` into a CSV/TSV COPY payload.
pub fn copy_encode_rows(
  columns : Array[String],
  rows : ArrayView[Row],
  options~ : CopyOptions = CopyOptions::csv(),
) -> String raise DbError {
  let dialect = options.to_dialect()
  let writer = @mooncsv.Writer::new(dialect~) catch {
    e => raise QueryError("copy writer error: \{e}")
  }
  if options.header {
    writer.write_fields(columns[:]) catch {
      e => raise QueryError("copy header error: \{e}")
    }
  }
  for row in rows {
    if row.values.length() != columns.length() {
      raise QueryError(
        "copy row width mismatch: expected " +
        columns.length().to_string() +
        ", got " +
        row.values.length().to_string(),
      )
    }
    let cells = row.values.map(v => value_to_copy_cell(v, options.null_marker))
    writer.write_fields(cells[:]) catch {
      e => raise QueryError("copy row error: \{e}")
    }
  }
  writer.to_string() catch {
    e => raise QueryError("copy encode error: \{e}")
  }
}

///|
/// Decode a CSV/TSV COPY payload into [`Row`] values.
pub fn copy_decode_rows(
  input : StringView,
  columns~ : Array[String] = [],
  options~ : CopyOptions = CopyOptions::csv(),
) -> Array[Row] raise DbError {
  let dialect = options.to_dialect()
  let (hdr, records) = @mooncsv.parse_string(input, dialect~) catch {
    e => raise QueryError("copy parse error: \{e}")
  }
  let cols = match hdr {
    Some(h) => h.fields().to_owned()
    None => columns
  }
  let out : Array[Row] = []
  for rec in records {
    out.push(record_to_row(rec.fields(), cols, options.null_marker))
  }
  out
}

///|
/// Incremental byte-chunk COPY decoder backed by `@mooncsv.StreamReader`.
pub struct CopyStreamDecoder {
  priv reader : @mooncsv.StreamReader
  priv mut cols : Array[String]
  priv has_header : Bool
  priv null_marker : String
  priv mut header_consumed : Bool
}

///|
/// Create a streaming COPY decoder for arbitrary incoming byte chunks.
pub fn CopyStreamDecoder::new(
  columns~ : Array[String] = [],
  options~ : CopyOptions = CopyOptions::csv(),
) -> CopyStreamDecoder raise DbError {
  let dialect = options.to_dialect()
  let reader = @mooncsv.StreamReader::new(dialect~) catch {
    e => raise QueryError("copy stream error: \{e}")
  }
  {
    reader,
    cols: columns,
    has_header: options.header,
    null_marker: options.null_marker,
    header_consumed: false,
  }
}

///|
/// Return the resolved column names (populated once the header is read when `header` is true).
pub fn CopyStreamDecoder::columns(self : CopyStreamDecoder) -> Array[String] {
  self.cols
}

///|
fn CopyStreamDecoder::sync_headers(
  self : CopyStreamDecoder,
) -> Unit raise DbError {
  if self.has_header && !self.header_consumed {
    if self.reader.headers() is Some(hdr) {
      let srec = hdr.to_string_record() catch {
        e => raise QueryError("copy utf8 error: \{e}")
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
) -> Row raise DbError {
  let srec = rec.to_string_record() catch {
    e => raise QueryError("copy utf8 error: \{e}")
  }
  record_to_row(srec.fields(), self.cols, self.null_marker)
}

///|
/// Feed the next byte chunk and return every complete decoded [`Row`].
pub fn CopyStreamDecoder::push(
  self : CopyStreamDecoder,
  chunk : BytesView,
) -> Array[Row] raise DbError {
  let recs = self.reader.push(chunk) catch {
    e => raise QueryError("copy stream parse error: \{e}")
  }
  self.sync_headers()
  let out : Array[Row] = []
  for rec in recs {
    out.push(self.consume_record(rec))
  }
  out
}

///|
/// Flush any trailing unterminated record at EOF.
pub fn CopyStreamDecoder::finish(
  self : CopyStreamDecoder,
) -> Array[Row] raise DbError {
  let last = self.reader.finish() catch {
    e => raise QueryError("copy stream finish error: \{e}")
  }
  self.sync_headers()
  match last {
    Some(rec) => [self.consume_record(rec)]
    None => []
  }
}
