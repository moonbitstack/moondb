// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The MySQL binary prepared-statement protocol: COM_STMT_PREPARE,
// COM_STMT_EXECUTE (with binary parameter encoding), COM_STMT_CLOSE,
// COM_STMT_SEND_LONG_DATA, and COM_RESET_CONNECTION.

///|
/// `MYSQL_TYPE_NULL`: a bound parameter that is SQL `NULL` (no value follows).
const MYSQL_TYPE_NULL : Int32 = 6

///|
/// `MYSQL_TYPE_VAR_STRING`: a parameter bound as a length-encoded byte string.
const MYSQL_TYPE_VAR_STRING : Int32 = 253

///|
/// `MYSQL_TYPE_BLOB`: a parameter bound as raw binary.
const MYSQL_TYPE_BLOB : Int32 = 252

///|
/// The server's reply to COM_STMT_PREPARE: the statement handle and how many
/// parameters and result columns the statement has.
pub(all) struct StmtOk {
  id : Int32
  num_columns : Int32
  num_params : Int32
}

///|
/// COM_STMT_PREPARE (`0x16`): the SQL text follows the command byte.
pub fn build_stmt_prepare(sql : String) -> Bytes {
  let buf = Buffer()
  buf.write_byte(b'\x16')
  buf.write_bytesview(@utf8.encode(sql)[:])
  buf.to_bytes()
}

///|
/// Decode the COM_STMT_PREPARE_OK packet: `0x00`, statement id (LE32), column
/// count (LE16), parameter count (LE16), one reserved byte, warning count (LE16).
pub fn parse_stmt_prepare_ok(payload : Bytes) -> StmtOk raise MysqlError {
  let r = PacketReader::new(payload)
  guard r.u8() == 0x00 else {
    raise ProtocolError("expected COM_STMT_PREPARE_OK")
  }
  let id = r.uint_le(4).to_int()
  let num_columns = r.uint_le(2).to_int()
  let num_params = r.uint_le(2).to_int()
  r.skip(1) |> ignore // reserved
  r.uint_le(2) |> ignore // warning count
  { id, num_columns, num_params, }
}

///|
/// COM_STMT_CLOSE (`0x19`): the statement id; the server answers nothing.
pub fn build_stmt_close(id : Int32) -> Bytes {
  let buf = Buffer()
  buf.write_byte(b'\x19')
  put_uint_le(buf, id.to_int64(), 4)
  buf.to_bytes()
}

///|
/// COM_RESET_CONNECTION (`0x1F`): resets session state (temporary tables,
/// user variables, open transactions, prepared statements) without closing the TCP
/// socket or re-authenticating.
pub fn build_reset_connection() -> Bytes {
  b"\x1f"
}

///|
/// How much of one parameter a `COM_STMT_SEND_LONG_DATA` packet carries, and the
/// length at which a parameter stops travelling inside the execute packet and is
/// streamed this way instead.
pub let long_data_chunk : Int32 = 1048576

///|
/// COM_STMT_SEND_LONG_DATA (`0x18`): statement id, parameter index, then one slice of
/// that parameter's value.
pub fn build_stmt_send_long_data(
  id : Int32,
  param : Int32,
  chunk : Bytes,
) -> Bytes {
  let buf = Buffer()
  buf.write_byte(b'\x18')
  put_uint_le(buf, id.to_int64(), 4)
  put_uint_le(buf, param.to_int64(), 2)
  buf.write_bytesview(chunk[:])
  buf.to_bytes()
}

///|
/// The slices of parameter `index` to send with `COM_STMT_SEND_LONG_DATA`, in order.
/// Empty when the value fits in the execute packet or is `NULL`.
pub fn long_data_slices(
  params : Array[@moondb.Value],
  index : Int32,
) -> Array[Bytes] {
  let slices : Array[Bytes] = []
  if index < 0 ||
    index >= params.length() ||
    params[index] is @moondb.Value::Null {
    return slices
  }
  let value = param_bytes(params[index])
  if value.length() < long_data_chunk {
    return slices
  }
  let mut offset = 0
  while offset < value.length() {
    let end = if offset + long_data_chunk < value.length() {
      offset + long_data_chunk
    } else {
      value.length()
    }
    slices.push(value[offset:end].to_owned())
    offset = end
  }
  slices
}

///|
/// The parameter indexes, ascending, whose value is streamed rather than inlined.
pub fn long_data_params(params : Array[@moondb.Value]) -> Array[Int32] {
  let indexes : Array[Int32] = []
  for i in 0..<params.length() {
    if long_data_slices(params, i).length() > 0 {
      indexes.push(i)
    }
  }
  indexes
}

///|
fn is_streamed(streamed : Array[Int32], index : Int32) -> Bool {
  for s in streamed {
    if s == index {
      return true
    }
  }
  false
}

///|
/// COM_STMT_EXECUTE (`0x17`) for statement `id`, binding `params` out-of-band.
pub fn build_stmt_execute(
  id : Int32,
  params : Array[@moondb.Value],
  streamed~ : Array[Int32] = [],
) -> Bytes {
  let buf = Buffer()
  buf.write_byte(b'\x17')
  put_uint_le(buf, id.to_int64(), 4)
  buf.write_byte(b'\x00') // flags: CURSOR_TYPE_NO_CURSOR
  put_uint_le(buf, 1L, 4) // iteration count
  let n = params.length()
  if n > 0 {
    let bitmap_len = (n + 7) / 8
    for byte_i in 0..<bitmap_len {
      let mut b = 0
      for bit in 0..<8 {
        let idx = byte_i * 8 + bit
        if idx < n && params[idx] is @moondb.Value::Null {
          b = b | (1 << bit)
        }
      }
      buf.write_byte(b.to_byte())
    }
    buf.write_byte(b'\x01') // new_params_bound_flag
    for p in params {
      put_uint_le(buf, param_type(p).to_int64(), 2)
    }
    for i in 0..<n {
      if params[i] is @moondb.Value::Null || is_streamed(streamed, i) {
        continue
      }
      put_lenenc_bytes(buf, param_bytes(params[i]))
    }
  }
  buf.to_bytes()
}

///|
fn param_type(p : @moondb.Value) -> Int32 {
  match p {
    @moondb.Value::Null => MYSQL_TYPE_NULL
    @moondb.Value::Blob(_)
    | @moondb.Value::Uuid(_)
    | @moondb.Value::Vector(_) => MYSQL_TYPE_BLOB
    _ => MYSQL_TYPE_VAR_STRING
  }
}

///|
/// The bytes bound for a non-NULL parameter: binary values stay raw bytes,
/// vectors encode as packed little-endian IEEE 754 `f32`, and everything else is
/// its text form (which MySQL coerces to the target column type).
fn param_bytes(p : @moondb.Value) -> Bytes {
  match p {
    @moondb.Value::Null => b""
    @moondb.Value::Bool(v) => @utf8.encode(if v { "1" } else { "0" })
    @moondb.Value::Int(v) => @utf8.encode(v.to_string())
    @moondb.Value::Int64(v) => @utf8.encode(v.to_string())
    @moondb.Value::Float(v) => @utf8.encode(v.to_string())
    @moondb.Value::Double(v) => @utf8.encode(v.to_string())
    @moondb.Value::Text(v) => @utf8.encode(v)
    @moondb.Value::Blob(v) => v
    @moondb.Value::Time(v) => @utf8.encode(v)
    @moondb.Value::Numeric(v) => @utf8.encode(v)
    @moondb.Value::Uuid(v) => v
    @moondb.Value::Json(v) => @utf8.encode(v)
    @moondb.Value::Array(_) => @utf8.encode(p.json_text())
    @moondb.Value::Vector(xs) => encode_vector_bytes(xs)
  }
}
