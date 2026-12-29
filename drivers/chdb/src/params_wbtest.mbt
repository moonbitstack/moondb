// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "url_encode percent-encodes reserved bytes via moonurl" {
  assert_eq(url_encode(@utf8.encode("abc-123._~")), "abc-123._~")
  assert_eq(
    url_encode(@utf8.encode("a b&c/你好")),
    "a%20b%26c%2F%E4%BD%A0%E5%A5%BD",
  )
}

///|
test "bind handles Float, Vector and skips quotes/comments" {
  let vec : FixedArray[Float] = [1.0, 2.5]
  let bound = bind("SELECT '?', /* ? */ -- ?\n ?, ?", [
    @moondb.Value::Float(1.5),
    @moondb.Value::Vector(vec),
  ])
  assert_eq(
    bound.sql,
    "SELECT '?', /* ? */ -- ?\n {p1:Float32}, {p2:Array(Float32)}",
  )
  assert_eq(bound.params.length(), 2)
  assert_eq(bound.params[0].0, "p1")
  assert_eq(bound.params[1].0, "p2")
  assert_eq(@utf8.decode(bound.params[1].1), "[1,2.5]")
}

///|
test "path includes query_id and session settings" {
  let conn : ClickHouseConn = {
    host: "127.0.0.1",
    port: 8123,
    user: "default",
    password: "",
    database: "analytics",
    query_id: Some("req-42"),
    settings: [("max_threads", "4")],
    closed: false,
    in_transaction: false,
  }
  conn.set_setting("max_threads", "8")
  let bound = bind("SELECT ?", [@moondb.Value::Int(7)])
  let p = conn.path("RowBinaryWithNamesAndTypes", bound)
  assert_true(p.contains("database=analytics"))
  assert_true(p.contains("query_id=req-42"))
  assert_true(p.contains("max_threads=8"))
  assert_true(p.contains("param_p1=7"))
}
