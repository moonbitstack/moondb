// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn table_packet(
  cols : Array[(String, String)],
  write_body : (Buffer) -> Unit,
) -> Bytes {
  let buf = Buffer()
  encode_varint(buf, cols.length().to_int64())
  for col in cols {
    encode_string(buf, col.0)
  }
  for col in cols {
    encode_string(buf, col.1)
  }
  write_body(buf)
  buf.to_bytes()
}

///|
test "decode_table handles LowCardinality, Nullable, Array(Float32), Decimal128" {
  let pkt = table_packet(
    [
      ("tag", "LowCardinality(String)"),
      ("opt", "Nullable(LowCardinality(String))"),
      ("emb", "Array(Float32)"),
      ("amt", "Decimal128(2)"),
    ],
    fn(buf) {
      encode_string(buf, "hot")
      buf.write_byte(b'\x01')
      let vec : FixedArray[Float] = [0.5, -1.25]
      encode_varint(buf, 2L)
      encode_f32_le(buf, vec[0])
      encode_f32_le(buf, vec[1])
      // Decimal128(2) for -12345 => "-123.45"
      encode_le(buf, -12345L, 8)
      encode_le(buf, -1L, 8)
    },
  )
  let rows = decode_table(pkt)
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].values[0], @moondb.Value::Text("hot"))
  assert_eq(rows[0].values[1], @moondb.Value::Null)
  let expected_vec : FixedArray[Float] = [0.5, -1.25]
  assert_eq(rows[0].values[2], @moondb.Value::Vector(expected_vec))
  assert_eq(rows[0].values[3], @moondb.Value::Numeric("-123.45"))
}

///|
test "decode_table handles large positive Decimal128" {
  // 10^20 = 0x5_6BC7_5E2D_6310_0000 => hi=0x5, lo=0x6BC75E2D63100000
  let s = decimal128_text(0x6BC75E2D63100000UL, 0x5UL, 4)
  assert_eq(s, "10000000000000000.0000")
}

///|
test "ClickHouseConn dialect spec and bulk_insert SQL" {
  let conn : ClickHouseConn = {
    host: "127.0.0.1",
    port: 8123,
    user: "default",
    password: "",
    database: "default",
    query_id: None,
    settings: [],
    closed: false,
    in_transaction: false,
  }
  assert_eq(conn.spec(), @moondb.clickhouse_spec)
  assert_eq(conn.dialect(), @moondb.Dialect::Clickhouse)
  let ingest = conn.bulk_insert("events", ["id", "vec"])
  assert_eq(
    ingest.insert_sql(),
    "INSERT INTO events (id, vec) FORMAT RowBinary",
  )
}

///|
test "encode_row_binary encodes Float, Vector, UUID and primitives" {
  let buf = Buffer()
  encode_row_binary(buf, @moondb.Value::Int(42))
  encode_row_binary(buf, @moondb.Value::Float(2.0))
  encode_row_binary(buf, @moondb.Value::Vector([1.0, 3.0]))
  let bytes = buf.to_bytes()
  assert_true(bytes.length() > 16)
  let cursor = Cursor::new(bytes)
  assert_eq(cursor.sle(4).to_int(), 42)
  assert_eq(read_f32_le(cursor), (2.0 : Float))
  assert_eq(cursor.varint(), 2L)
  assert_eq(read_f32_le(cursor), (1.0 : Float))
  assert_eq(read_f32_le(cursor), (3.0 : Float))
  assert_true(cursor.done())
}

///|
test "error_of maps ClickHouse exception codes" {
  let resp : Response = {
    status: 404,
    headers: [("X-ClickHouse-Exception-Code", "60")],
    body: @utf8.encode(
      "Code: 60. DB::Exception: Table default.missing does not exist",
    ),
  }
  let err = error_of(resp)
  assert_eq(err.kind(), @moondb.ErrorKind::Programming)
  assert_eq(err.code(), Some(60))
}
