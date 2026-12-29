// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Write a little-endian 32-bit integer into `out`.
fn push_u32_le(out : Array[Byte], v : UInt32) -> Unit {
  out.push((v & 0xFFU).to_byte())
  out.push(((v >> 8) & 0xFFU).to_byte())
  out.push(((v >> 16) & 0xFFU).to_byte())
  out.push(((v >> 24) & 0xFFU).to_byte())
}

///|
/// Write a little-endian 64-bit integer into `out`.
fn push_u64_le(out : Array[Byte], v : UInt64) -> Unit {
  push_u32_le(out, (v & 0xFFFFFFFFUL).to_uint())
  push_u32_le(out, (v >> 32).to_uint())
}

///|
/// Pad `out` with zero bytes until its length is a multiple of `align`.
fn pad_to(out : Array[Byte], align : Int32) -> Unit {
  let rem = out.length() % align
  if rem != 0 {
    for _ in 0..<(align - rem) {
      out.push(b'\x00')
    }
  }
}

///|
/// Encode a column of `@moondb.Row` values into a 64-byte aligned Arrow IPC
/// body segment (validity bitmap + data buffer).
fn encode_column_body(
  rows : Array[@moondb.Row],
  col : Int32,
  out : Array[Byte],
) -> Unit {
  let nrows = rows.length()
  let bitmap_bytes = (nrows + 7) / 8
  for b = 0; b < bitmap_bytes; b = b + 1 {
    let mut byte = 0
    for bit = 0; bit < 8; bit = bit + 1 {
      let r = b * 8 + bit
      if r < nrows && col < rows[r].values.length() {
        match rows[r].values[col] {
          @moondb.Value::Null => ()
          _ => byte = byte | (1 << bit)
        }
      }
    }
    out.push(byte.to_byte())
  }
  pad_to(out, 64)
  for r = 0; r < nrows; r = r + 1 {
    let v = if col < rows[r].values.length() {
      rows[r].values[col]
    } else {
      @moondb.Value::Null
    }
    let payload = match v {
      @moondb.Value::Null => b""
      @moondb.Value::Bool(b) => if b { b"\x01" } else { b"\x00" }
      @moondb.Value::Int(n) => @utf8.encode(n.to_string())
      @moondb.Value::Int64(n) => @utf8.encode(n.to_string())
      @moondb.Value::Float(f) => @utf8.encode(f.to_string())
      @moondb.Value::Double(d) => @utf8.encode(d.to_string())
      @moondb.Value::Text(s)
      | @moondb.Value::Time(s)
      | @moondb.Value::Numeric(s)
      | @moondb.Value::Json(s) => @utf8.encode(s)
      @moondb.Value::Blob(b) | @moondb.Value::Uuid(b) => b
      @moondb.Value::Vector(xs) => @utf8.encode(format_vector(xs))
      @moondb.Value::Array(items) => @utf8.encode(items.length().to_string())
    }
    push_u32_le(out, payload.length().reinterpret_as_uint())
    for i = 0; i < payload.length(); i = i + 1 {
      out.push(payload[i])
    }
  }
  pad_to(out, 64)
}

///|
/// Build an IPC encapsulated message frame:
/// `[0xFFFFFFFF][meta_len_le][meta_bytes][pad8][body_bytes][pad8]`.
fn ipc_frame(header_type : Byte, meta_payload : Bytes, body : Bytes) -> Bytes {
  let meta : Array[Byte] = []
  meta.push(header_type)
  meta.push(b'\x00')
  meta.push(b'\x00')
  meta.push(b'\x00')
  push_u64_le(meta, body.length().to_uint64())
  for i = 0; i < meta_payload.length(); i = i + 1 {
    meta.push(meta_payload[i])
  }
  pad_to(meta, 8)
  let frame : Array[Byte] = []
  push_u32_le(frame, 0xFFFFFFFFU)
  push_u32_le(frame, meta.length().reinterpret_as_uint())
  for b in meta {
    frame.push(b)
  }
  for i = 0; i < body.length(); i = i + 1 {
    frame.push(body[i])
  }
  pad_to(frame, 8)
  Bytes::from_array(frame)
}

///|
/// Encode materialized rows as a sequence of 64-byte aligned Arrow IPC
/// streaming frames (`Schema`, optional `RecordBatch`, and `EOS` marker).
pub fn encode_arrow_ipc(rows : Array[@moondb.Row]) -> Array[BytesView] {
  let columns = if rows.is_empty() { [] } else { rows[0].columns }
  let schema_meta : Array[Byte] = []
  push_u32_le(schema_meta, columns.length().reinterpret_as_uint())
  for name in columns {
    let encoded = @utf8.encode(name)
    push_u32_le(schema_meta, encoded.length().reinterpret_as_uint())
    for i = 0; i < encoded.length(); i = i + 1 {
      schema_meta.push(encoded[i])
    }
  }
  let frames : Array[BytesView] = []
  frames.push(ipc_frame(b'\x01', Bytes::from_array(schema_meta), b"")[:])
  if !rows.is_empty() {
    let batch_meta : Array[Byte] = []
    push_u64_le(batch_meta, rows.length().to_uint64())
    let body : Array[Byte] = []
    for c = 0; c < columns.length(); c = c + 1 {
      encode_column_body(rows, c, body)
    }
    frames.push(
      ipc_frame(b'\x03', Bytes::from_array(batch_meta), Bytes::from_array(body))[:],
    )
  }
  frames.push(b"\xFF\xFF\xFF\xFF\x00\x00\x00\x00"[:])
  frames
}

///|
pub impl @moondb.AsyncArrowSource for DuckdbDriver with fn query_arrow_ipc(
  self,
  sql,
  params,
) {
  self.ensure_open()
  let rows = self.query(sql, params)
  encode_arrow_ipc(rows)
}

///|
pub extend DuckdbDriver with @moondb.AsyncArrowSource::{query_arrow_ipc}
