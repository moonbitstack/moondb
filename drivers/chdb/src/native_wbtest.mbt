// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv struct FakeChdbSession {
  mut last_sql : String
  mut last_format : String
  mut last_params : Array[(String, Bytes)]
  mut response : ChdbResponse
  mut closed : Bool
}

///|
fn FakeChdbSession::new(response : ChdbResponse) -> FakeChdbSession {
  { last_sql: "", last_format: "", last_params: [], response, closed: false, }
}

///|
impl ChdbSession for FakeChdbSession with fn query_raw(
  self,
  sql,
  format,
  params,
) {
  self.last_sql = sql
  self.last_format = format
  self.last_params = params
  self.response
}

///|
impl ChdbSession for FakeChdbSession with fn close(self) {
  self.closed = true
}

///|
test "ChdbConn queries RowBinaryWithNamesAndTypes via injectable session" {
  let pkt = table_packet([("id", "Int32"), ("name", "String")], fn(buf) {
    encode_le(buf, 7L, 4)
    encode_string(buf, "chdb")
  })
  let fake = FakeChdbSession::new(ChdbResponse::ok(pkt, rows_read=1L))
  let conn = ChdbConn::new(fake)
  assert_eq(conn.database(), "default")
  assert_eq(conn.spec(), @moondb.clickhouse_spec)
  assert_eq(conn.dialect(), @moondb.Dialect::Clickhouse)
  let rows = conn.query("SELECT id, name FROM t WHERE id = ?", [
    @moondb.Value::Int(7),
  ])
  assert_eq(fake.last_format, "RowBinaryWithNamesAndTypes")
  assert_eq(fake.last_sql, "SELECT id, name FROM t WHERE id = {p1:Int32}")
  assert_eq(fake.last_params.length(), 1)
  assert_eq(fake.last_params[0].0, "p1")
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].values[0], @moondb.Value::Int(7))
  assert_eq(rows[0].values[1], @moondb.Value::Text("chdb"))
  assert_true(conn.ping())
  conn.close()
  assert_true(fake.closed)
  assert_true(!conn.ping())
}

///|
test "ChdbConn execute reports rows_written and maps engine errors" {
  let fake = FakeChdbSession::new(ChdbResponse::ok(b"", rows_written=42L))
  let conn = ChdbConn::new(fake, config=ChdbConfig::new(path="/tmp/ch"))
  let res = conn.execute("INSERT INTO t VALUES (?)", [@moondb.Value::Int(1)])
  assert_eq(fake.last_format, "Null")
  assert_eq(res.rows_affected, 42L)
  fake.response = ChdbResponse::err(
    "Code: 60. DB::Exception: Table default.nope does not exist",
  )
  let failed = try {
    conn.query("SELECT * FROM nope", []) |> ignore
    false
  } catch {
    @moondb.DbError::Server(detail) =>
      detail.kind == @moondb.ErrorKind::Programming && detail.code == Some(60)
    _ => false
  }
  assert_true(failed)
}

///|
test "ChdbConn closed guard and transaction bookkeeping" {
  let fake = FakeChdbSession::new(ChdbResponse::ok(b""))
  let conn = ChdbConn::new(fake)
  conn.begin()
  assert_true(conn.in_transaction())
  conn.rollback()
  assert_true(!conn.in_transaction())
  conn.close()
  let raised = try {
    conn.execute("SELECT 1", []) |> ignore
    false
  } catch {
    @moondb.DbError::Closed => true
    _ => false
  }
  assert_true(raised)
}

///|
test "ChdbFormat renders ClickHouse format names" {
  assert_eq(
    ChdbFormat::RowBinaryWithNamesAndTypes.to_string(),
    "RowBinaryWithNamesAndTypes",
  )
  assert_eq(ChdbFormat::Native.to_string(), "Native")
  assert_eq(ChdbFormat::Custom("Parquet").to_string(), "Parquet")
}
