// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Bulk copy: rows travel in the protocol's own load format instead of as one INSERT per
// row. The statement `INSERT BULK` declares the shape of the stream and arms the table;
// what follows is a message of column metadata and row tokens, each row written straight
// into the stream. A thousand rows cost one round trip rather than a thousand.

///|
/// One column of a bulk stream: the name the `INSERT BULK` statement addresses it by, and
/// the TDS type its cells are written as.
priv struct BulkColumn {
  name : String
  ty : Int32
}

///|
/// The type a column is written as, inferred from its first non-`NULL` value.
fn bulk_type_of(value : @moondb.Value) -> Int32 {
  match value {
    @moondb.Value::Bool(_) => 0x68 // BITN
    @moondb.Value::Int(_) | @moondb.Value::Int64(_) => 0x26 // INTN
    @moondb.Value::Float(_) | @moondb.Value::Double(_) => 0x6D // FLTN
    @moondb.Value::Blob(_) => 0xA5 // BIGVARBINARY
    @moondb.Value::Uuid(_) => 0x24 // GUID
    _ => 0xE7 // NVARCHAR: text, vector, json, and everything that travels as text
  }
}

///|
/// The T-SQL type name a bulk column is declared with.
fn bulk_declaration(ty : Int32) -> String {
  if ty == 0x68 {
    "bit"
  } else if ty == 0x26 {
    "bigint"
  } else if ty == 0x6D {
    "float"
  } else if ty == 0xA5 {
    "varbinary(max)"
  } else if ty == 0x24 {
    "uniqueidentifier"
  } else {
    "nvarchar(max)"
  }
}

///|
/// The type of each column, taken from the first row that has a value in it.
fn bulk_columns(
  columns : Array[String],
  rows : Array[Array[@moondb.Value]],
) -> Array[BulkColumn] {
  let out : Array[BulkColumn] = []
  for i = 0; i < columns.length(); i = i + 1 {
    let mut ty = 0xE7
    let mut found = false
    for row in rows {
      if !found && i < row.length() && !row[i].is_null() {
        ty = bulk_type_of(row[i])
        found = true
      }
    }
    out.push({ name: columns[i], ty, })
  }
  out
}

///|
/// One cell in a row token.
fn put_cell(out : Buffer, ty : Int32, value : @moondb.Value) -> Unit {
  match ty {
    0x26 =>
      match value {
        @moondb.Value::Int(v) => {
          out.write_byte(b'\x08')
          put_u64(out, v.to_int64())
        }
        @moondb.Value::Int64(v) => {
          out.write_byte(b'\x08')
          put_u64(out, v)
        }
        @moondb.Value::Bool(v) => {
          out.write_byte(b'\x08')
          put_u64(out, if v { 1L } else { 0L })
        }
        _ => out.write_byte(b'\x00') // NULL
      }
    0x68 =>
      match value {
        @moondb.Value::Bool(v) => {
          out.write_byte(b'\x01')
          out.write_byte((if v { 1 } else { 0 }).to_byte())
        }
        _ => out.write_byte(b'\x00')
      }
    0x6D =>
      match value {
        @moondb.Value::Float(v) => {
          out.write_byte(b'\x08')
          put_u64(out, v.to_double().reinterpret_as_int64())
        }
        @moondb.Value::Double(v) => {
          out.write_byte(b'\x08')
          put_u64(out, v.reinterpret_as_int64())
        }
        _ => out.write_byte(b'\x00')
      }
    0xA5 =>
      match value {
        @moondb.Value::Blob(v) => plp(out, v)
        _ => plp_null(out)
      }
    0x24 =>
      match value {
        @moondb.Value::Uuid(v) => {
          out.write_byte(b'\x10')
          out.write_bytesview(v)
        }
        _ => out.write_byte(b'\x00')
      }
    _ =>
      match value {
        @moondb.Value::Null => plp_null(out)
        @moondb.Value::Array(_) | @moondb.Value::Vector(_) =>
          plp(out, @utf16.encode(value.json_text()))
        @moondb.Value::Text(v)
        | @moondb.Value::Time(v)
        | @moondb.Value::Numeric(v)
        | @moondb.Value::Json(v) => plp(out, @utf16.encode(v))
        @moondb.Value::Blob(v) => plp(out, v)
        @moondb.Value::Bool(v) =>
          plp(out, @utf16.encode(if v { "true" } else { "false" }))
        @moondb.Value::Int(v) => plp(out, @utf16.encode(v.to_string()))
        @moondb.Value::Int64(v) => plp(out, @utf16.encode(v.to_string()))
        @moondb.Value::Float(v) => plp(out, @utf16.encode(v.to_string()))
        @moondb.Value::Double(v) => plp(out, @utf16.encode(v.to_string()))
        @moondb.Value::Uuid(v) => plp(out, v)
      }
  }
}

///|
/// One column of the stream's `COLMETADATA`, type information and name included.
fn put_bulk_column(out : Buffer, column : BulkColumn) -> Unit {
  put_u32(out, 0) // user type
  put_u16(out, 0x01) // nullable
  out.write_byte(column.ty.to_byte())
  if column.ty == 0x26 || column.ty == 0x68 || column.ty == 0x6D {
    out.write_byte(b'\x08')
  } else if column.ty == 0x24 {
    out.write_byte(b'\x10')
  } else if column.ty == 0xE7 {
    put_u16(out, 0xFFFF)
    for b in [0x09, 0x04, 0xD0, 0x00, 0x34] {
      out.write_byte(b.to_byte())
    }
  } else {
    put_u16(out, 0xFFFF)
  }
  let name = @utf16.encode(column.name)
  out.write_byte((name.length() / 2).to_byte())
  out.write_bytesview(name)
}

///|
/// The whole bulk stream: the column metadata, one row token per row, and the `DONE` that
/// ends the message.
fn build_bulk_load(
  columns : Array[BulkColumn],
  rows : Array[Array[@moondb.Value]],
) -> Bytes {
  let out = Buffer()
  out.write_byte(b'\x81') // COLMETADATA
  put_u16(out, columns.length())
  for column in columns {
    put_bulk_column(out, column)
  }
  for row in rows {
    out.write_byte(b'\xd1') // ROW
    for i = 0; i < columns.length(); i = i + 1 {
      put_cell(out, columns[i].ty, row[i])
    }
  }
  out.write_byte(b'\xfd') // DONE
  put_u16(out, 0)
  put_u16(out, 0)
  put_u64(out, 0L)
  out.to_bytes()
}

///|
/// Copy `rows` into `table`, one cell per name in `columns`, and report how many rows the
/// server took.
pub async fn SqlServerConn::bulk_copy(
  self : SqlServerConn,
  table : String,
  columns : Array[String],
  rows : Array[Array[@moondb.Value]],
) -> Int64 raise @moondb.DbError {
  self.check_open()
  if columns.length() == 0 {
    raise @moondb.DbError::TypeError("bulk_copy needs at least one column")
  }
  for i = 0; i < rows.length(); i = i + 1 {
    if rows[i].length() != columns.length() {
      raise @moondb.DbError::TypeError(
        "row " +
        i.to_string() +
        " has " +
        rows[i].length().to_string() +
        " values for " +
        columns.length().to_string() +
        " columns",
      )
    }
  }
  if rows.length() == 0 {
    return 0L
  }
  let bulk = bulk_columns(columns, rows)
  let defs = Buffer()
  for i = 0; i < bulk.length(); i = i + 1 {
    if i > 0 {
      defs.write_bytesview(@utf8.encode(", "))
    }
    defs.write_bytesview(@utf8.encode("[" + bulk[i].name + "] "))
    defs.write_bytesview(@utf8.encode(bulk_declaration(bulk[i].ty)))
  }
  let statement = "INSERT BULK " +
    table +
    " (" +
    decode_lossy(defs.to_bytes()) +
    ")"
  self.run(statement, []) |> ignore
  self.wire.write_message(0x07, build_bulk_load(bulk, rows))
  let (_, payload) = self.wire.read_message()
  let response = parse_response(payload)
  match response.txn {
    Some(descriptor) => self.txn = descriptor
    None => ()
  }
  match response.failure {
    Some(detail) => raise error_of(detail)
    None => ()
  }
  response.rows_affected
}

///|
/// Chunked `BulkLoadBCP` (`0x07`) writer implementing `@moondb.AsyncBulkIngest`.
/// Rows are flushed in bounded chunks so arbitrarily large imports never reside
/// wholly in memory at once.
pub struct SqlServerBulkIngest {
  conn : SqlServerConn
  table : String
  columns : Array[String]
  batch_size : Int32
  mut buffer : Array[Array[@moondb.Value]]
  mut total : Int64
  mut closed : Bool
}

///|
/// Open a chunked `BulkLoadBCP` ingest session against `table`.
pub fn SqlServerConn::bulk_ingest(
  self : SqlServerConn,
  table : String,
  columns : Array[String],
  batch_size~ : Int32 = 1000,
) -> SqlServerBulkIngest raise @moondb.DbError {
  self.check_open()
  if columns.length() == 0 {
    raise @moondb.DbError::TypeError("bulk_ingest needs at least one column")
  }
  if batch_size <= 0 {
    raise @moondb.DbError::TypeError("bulk_ingest batch_size must be positive")
  }
  {
    conn: self,
    table,
    columns,
    batch_size,
    buffer: [],
    total: 0L,
    closed: false,
  }
}

///|
async fn SqlServerBulkIngest::flush_chunk(
  self : SqlServerBulkIngest,
) -> Unit raise @moondb.DbError {
  if self.buffer.length() == 0 {
    return
  }
  let chunk = self.buffer
  self.buffer = []
  let copied = self.conn.bulk_copy(self.table, self.columns, chunk)
  self.total += copied
}

///|
pub impl @moondb.AsyncBulkIngest for SqlServerBulkIngest with fn write_row(
  self,
  row,
) {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if row.length() != self.columns.length() {
    raise @moondb.DbError::TypeError(
      "row has " +
      row.length().to_string() +
      " values for " +
      self.columns.length().to_string() +
      " columns",
    )
  }
  self.buffer.push(row)
  if self.buffer.length() >= self.batch_size {
    self.flush_chunk()
  }
}

///|
pub impl @moondb.AsyncBulkIngest for SqlServerBulkIngest with fn finish(self) {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  self.closed = true
  self.flush_chunk()
  { rows_affected: self.total, last_insert_id: 0L, }
}

///|
pub impl @moondb.AsyncBulkIngest for SqlServerBulkIngest with fn abort(self) {
  self.closed = true
  self.buffer = []
}

///|
pub extend SqlServerBulkIngest with @moondb.AsyncBulkIngest::{
  write_row,
  write_batch,
  write_columns,
  finish,
  abort,
}
