// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "sqlite: Driver::spec returns open sqlite_spec" {
  let db = @moonsqlite.SqliteDriver::open(":memory:")
  assert_eq(db.spec(), @moondb.sqlite_spec)
  assert_eq(db.spec().name, "sqlite")
  assert_eq(db.spec().supports_vector, true)
  db.close()
}

///|
test "sqlite: Float and Vector values round-trip via sqlite-vec LE blob" {
  let db = @moonsqlite.SqliteDriver::open(":memory:")
  db.execute(
    "CREATE TABLE emb (id INTEGER PRIMARY KEY, score REAL, vec BLOB)",
    [],
  )
  |> ignore
  let v : FixedArray[Float] = [1.0, -2.5, 3.25]
  db.execute("INSERT INTO emb (id, score, vec) VALUES (?, ?, ?)", [
    @moondb.Value::Int(1),
    @moondb.Value::Float(1.5),
    @moondb.Value::Vector(v),
  ])
  |> ignore
  let rows = db.query("SELECT score, vec FROM emb WHERE id = 1", [])
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].double(0), 1.5)
  let raw = rows[0].blob(1)
  assert_eq(raw.length(), 12)
  let decoded = @moonsqlite.blob_to_vec(raw)
  assert_eq(decoded.length(), 3)
  assert_eq(decoded[0], 1.0)
  assert_eq(decoded[1], -2.5)
  assert_eq(decoded[2], 3.25)
  // Invalid byte length must raise TypeError.
  let bad = try {
    @moonsqlite.blob_to_vec(b"\x01\x02\x03") |> ignore
    false
  } catch {
    @moondb.DbError::TypeError(_) => true
    _ => false
  }
  assert_eq(bad, true)
  db.close()
}

///|
test "sqlite: begin_with ReadOnly rejects writes and restores query_only" {
  let db = @moonsqlite.SqliteDriver::open(":memory:")
  db.execute("CREATE TABLE items (n INTEGER)", []) |> ignore
  db.begin_with(@moondb.TxOptions::read_only())
  let denied = try {
    db.execute("INSERT INTO items VALUES (1)", []) |> ignore
    false
  } catch {
    e => e.kind() == @moondb.ErrorKind::Operational
  }
  assert_eq(denied, true)
  db.rollback()
  // After rollback, normal writes must work again.
  db.execute("INSERT INTO items VALUES (2)", []) |> ignore
  assert_eq(db.query("SELECT n FROM items", [])[0].int(0), 2)
  db.begin_with(
    @moondb.TxOptions::serializable(access=@moondb.AccessMode::ReadWrite),
  )
  db.execute("INSERT INTO items VALUES (3)", []) |> ignore
  db.commit()
  assert_eq(db.query("SELECT n FROM items", []).length(), 2)
  db.close()
}

///|
test "sqlite: SqliteConfig presets apply pragmas and cache capacity" {
  let cfg = @moonsqlite.SqliteConfig::wal(busy_timeout_ms=2500)
  let script = cfg.to_script()
  assert_eq(script.contains("PRAGMA foreign_keys = ON"), true)
  assert_eq(script.contains("PRAGMA journal_mode = WAL"), true)
  assert_eq(script.contains("PRAGMA busy_timeout = 2500"), true)
  let db = @moonsqlite.SqliteDriver::open(":memory:", config={
    ..@moonsqlite.SqliteConfig::default(),
    foreign_keys: true,
    stmt_cache_capacity: 2,
  })
  assert_eq(db.query("PRAGMA foreign_keys", [])[0].int(0), 1)
  db.close()
}

///|
test "sqlite: BulkIngest commits atomically and abort rolls back savepoint" {
  let db = @moonsqlite.SqliteDriver::open(":memory:")
  db.execute("CREATE TABLE log (id INTEGER PRIMARY KEY, msg TEXT)", [])
  |> ignore
  // Standalone commit via bulk_insert.
  let b1 = db.bulk_insert("log", ["id", "msg"])
  b1.write_row([@moondb.Value::Int(1), @moondb.Value::Text("a")])
  b1.write_batch([
    [@moondb.Value::Int(2), @moondb.Value::Text("b")],
    [@moondb.Value::Int(3), @moondb.Value::Text("c")],
  ])
  let res = b1.finish()
  assert_eq(res.rows_affected, 3L)
  assert_eq(db.query("SELECT count(*) FROM log", [])[0].int64(0), 3L)
  // Abort inside an active transaction must not lose outer rows.
  db.begin()
  db.execute("INSERT INTO log VALUES (4, 'outer')", []) |> ignore
  let b2 = db.bulk_insert("log", ["id", "msg"])
  b2.write_row([@moondb.Value::Int(5), @moondb.Value::Text("inner")])
  b2.abort()
  b2.abort() // idempotent
  db.commit()
  let rows = db.query("SELECT id FROM log ORDER BY id", [])
  assert_eq(rows.length(), 4)
  assert_eq(rows[3].int(0), 4)
  // Post-finish write raises Closed.
  let closed_err = try {
    b1.write_row([@moondb.Value::Int(9), @moondb.Value::Text("late")])
    false
  } catch {
    @moondb.DbError::Closed => true
    _ => false
  }
  assert_eq(closed_err, true)
  db.close()
}

///|
test "sqlite: bounded StmtCache hits, evicts LRU, and cleans up on close" {
  let db = @moonsqlite.SqliteDriver::open(":memory:", config={
    ..@moonsqlite.SqliteConfig::default(),
    stmt_cache_capacity: 2,
  })
  db.execute("CREATE TABLE kv (k TEXT, v INTEGER)", []) |> ignore
  let s1 = "INSERT INTO kv VALUES (?, 1)"
  let s2 = "INSERT INTO kv VALUES (?, 2)"
  let s3 = "INSERT INTO kv VALUES (?, 3)"
  db.exec_cached(s1, [@moondb.Value::Text("a")]) |> ignore
  assert_eq(db.stmt_cache_len(), 1)
  assert_eq(db.stmt_cache_misses(), 1L)
  db.exec_cached(s1, [@moondb.Value::Text("b")]) |> ignore
  assert_eq(db.stmt_cache_hits(), 1L)
  db.exec_cached(s2, [@moondb.Value::Text("c")]) |> ignore
  assert_eq(db.stmt_cache_len(), 2)
  db.exec_cached(s3, [@moondb.Value::Text("d")]) |> ignore
  assert_eq(db.stmt_cache_len(), 2)
  assert_eq(db.stmt_cache_evictions(), 1L)
  let rows = db.query_cached("SELECT count(*) FROM kv", [])
  assert_eq(rows[0].int64(0), 4L)
  assert_eq(db.stmt_cache_len(), 2)
  assert_eq(db.stmt_cache_evictions(), 2L)
  db.clear_stmt_cache()
  assert_eq(db.stmt_cache_len(), 0)
  db.close()
}
