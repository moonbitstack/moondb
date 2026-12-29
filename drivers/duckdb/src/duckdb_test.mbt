// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The engine is loaded at run time, so these tests need it to be there. `MOONDUCKDB_LIBRARY`
// names it; without it the driver says which name it looked for, and that message is
// itself worth a test.

///|
fn engine_available() -> Bool {
  try {
    let db = @moonduckdb.DuckdbDriver::open(":memory:")
    db.close()
    true
  } catch {
    _ => false
  }
}

///|
test "without the engine, opening says which name was looked for" {
  if engine_available() {
    return
  }
  let message = try {
    @moonduckdb.DuckdbDriver::open(":memory:") |> ignore
    ""
  } catch {
    @moondb.DbError::ConnectError(m) => m
    _ => "wrong error"
  }
  assert_true(message.contains("DuckDB"))
}

///|
test "an in-memory database answers a query" {
  guard engine_available() else { return }
  let db = @moonduckdb.DuckdbDriver::open(":memory:")
  db.exec_script("CREATE TABLE hero (id INTEGER PRIMARY KEY, name VARCHAR)")
  let changed = db.execute("INSERT INTO hero VALUES (?, ?)", [
    @moondb.Value::Int(1),
    @moondb.Value::Text("Nova"),
  ])
  assert_eq(changed.rows_affected, 1L)
  let rows = db.query("SELECT name FROM hero WHERE id = ?", [
    @moondb.Value::Int(1),
  ])
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].text_by("name"), "Nova")
  db.close()
}

///|
test "every value case reads back as the type it was written as" {
  guard engine_available() else { return }
  let db = @moonduckdb.DuckdbDriver::open(":memory:")
  db.exec_script(
    "CREATE TABLE probe (n BIGINT, score DOUBLE, label VARCHAR, payload BLOB, flag BOOLEAN, missing VARCHAR)",
  )
  db.execute("INSERT INTO probe VALUES (?, ?, ?, ?, ?, ?)", [
    @moondb.Value::Int64(9000000000L),
    @moondb.Value::Double(1.5),
    @moondb.Value::Text("Nova"),
    @moondb.Value::Blob(b"\x00\x01\xfe"),
    @moondb.Value::Bool(true),
    @moondb.Value::Null,
  ])
  |> ignore
  let rows = db.query(
    "SELECT n, score, label, payload, flag, missing FROM probe",
    [],
  )
  let row = rows[0]
  assert_eq(row.int64_by("n"), 9000000000L)
  assert_eq(row.double_by("score"), 1.5)
  assert_eq(row.text_by("label"), "Nova")
  assert_eq(row.blob_by("payload"), b"\x00\x01\xfe")
  assert_true(row.bool_by("flag"))
  assert_true(row.values[5] == @moondb.Value::Null)
  db.close()
}

///|
test "a rollback discards the work and a commit keeps it" {
  guard engine_available() else { return }
  let db = @moonduckdb.DuckdbDriver::open(":memory:")
  db.exec_script("CREATE TABLE t (id INTEGER)")
  db.begin()
  db.execute("INSERT INTO t VALUES (1)", []) |> ignore
  db.rollback()
  assert_eq(db.query("SELECT id FROM t", []).length(), 0)
  db.begin()
  db.execute("INSERT INTO t VALUES (2)", []) |> ignore
  db.commit()
  assert_eq(db.query("SELECT id FROM t", []).length(), 1)
  db.close()
}

///|
test "a prepared handle runs twice with new values" {
  guard engine_available() else { return }
  let db = @moonduckdb.DuckdbDriver::open(":memory:")
  db.exec_script("CREATE TABLE t (id INTEGER, label VARCHAR)")
  let stmt = db.prepare("INSERT INTO t VALUES (?, ?)")
  stmt.bind([@moondb.Value::Int(1), @moondb.Value::Text("a")])
  stmt.execute() |> ignore
  stmt.bind([@moondb.Value::Int(2), @moondb.Value::Text("b")])
  stmt.execute() |> ignore
  assert_eq(db.query("SELECT COUNT(*) AS n FROM t", [])[0].int64_by("n"), 2L)
  assert_eq(stmt.sql(), "INSERT INTO t VALUES (?, ?)")
  stmt.close()
  let refused = try {
    stmt.query() |> ignore
    false
  } catch {
    @moondb.DbError::Closed => true
    _ => false
  }
  assert_true(refused)
  db.close()
}

///|
test "the driver names a dialect and open spec of its own" {
  guard engine_available() else { return }
  let db = @moonduckdb.DuckdbDriver::open(":memory:")
  assert_eq(db.dialect(), @moondb.Dialect::Duckdb)
  assert_eq(db.spec(), @moondb.duckdb_spec)
  assert_eq(db.spec().placeholder(1), "?")
  assert_false(db.spec().supports_savepoints)
  assert_true(db.spec().supports_vector)
  assert_true(db.capabilities().transactions)
  assert_false(db.capabilities().savepoints)
  assert_true(db.ping())
  db.close()
  assert_false(db.ping())
}

///|
test "format_vector renders DuckDB array literals" {
  let empty : FixedArray[Float] = []
  assert_eq(@moonduckdb.format_vector(empty), "[]")
  let vec : FixedArray[Float] = [1.0, 2.5, -0.5]
  assert_eq(@moonduckdb.format_vector(vec), "[1,2.5,-0.5]")
}

///|
test "encode_arrow_ipc emits aligned Schema, RecordBatch, and EOS frames" {
  let empty_frames = @moonduckdb.encode_arrow_ipc([])
  assert_eq(empty_frames.length(), 2)
  assert_eq(empty_frames[0].length() % 8, 0)
  assert_eq(empty_frames[1].to_owned(), b"\xFF\xFF\xFF\xFF\x00\x00\x00\x00")
  let rows : Array[@moondb.Row] = [
    {
      columns: ["id", "vec"],
      values: [@moondb.Value::Int(1), @moondb.Value::Vector([1.0, 2.0])],
    },
    {
      columns: ["id", "vec"],
      values: [@moondb.Value::Float(2.5), @moondb.Value::Null],
    },
  ]
  let frames = @moonduckdb.encode_arrow_ipc(rows)
  assert_eq(frames.length(), 3)
  assert_eq(frames[0].length() % 8, 0)
  assert_eq(frames[1].length() % 8, 0)
  assert_eq(frames[2].to_owned(), b"\xFF\xFF\xFF\xFF\x00\x00\x00\x00")
}

///|
test "bulk appender inserts rows atomically and supports rollback on abort" {
  guard engine_available() else { return }
  let db = @moonduckdb.DuckdbDriver::open(":memory:")
  db.exec_script("CREATE TABLE items (id INTEGER, score FLOAT)")
  let app = db.appender("items", batch_size=2)
  app.write_row([@moondb.Value::Int(1), @moondb.Value::Float(1.25)])
  app.write_row([@moondb.Value::Int(2), @moondb.Value::Float(2.5)])
  app.write_row([@moondb.Value::Int(3), @moondb.Value::Float(3.75)])
  let res = app.finish()
  assert_eq(res.rows_affected, 3L)
  assert_true(app.is_closed())
  assert_eq(
    db.query("SELECT COUNT(*) AS n FROM items", [])[0].int64_by("n"),
    3L,
  )
  let aborted = db.appender("items")
  aborted.write_row([@moondb.Value::Int(4), @moondb.Value::Float(4.0)])
  aborted.abort()
  assert_true(aborted.is_closed())
  assert_eq(
    db.query("SELECT COUNT(*) AS n FROM items", [])[0].int64_by("n"),
    3L,
  )
  db.close()
}
