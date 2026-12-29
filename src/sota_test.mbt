// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "value float and vector round-trip" {
  let f : Float = Float::from_double(1.5)
  let vf : @moondb.Value = @moondb.ToValue::to_value(f)
  assert_eq(vf.kind(), "Float")
  assert_eq(vf.json_text(), "1.5")
  let f2 : Float = @moondb.FromValue::from_value(vf)
  assert_eq(f2, f)

  let vec : FixedArray[Float] = [
    Float::from_int(1),
    Float::from_int(2),
    Float::from_int(3),
  ]
  let vv : @moondb.Value = @moondb.ToValue::to_value(vec)
  assert_eq(vv.kind(), "Vector")
  assert_eq(vv.json_text(), "[1,2,3]")
  assert_eq("\{vv}", "Vector(3 dims)")
  let vec2 : FixedArray[Float] = @moondb.FromValue::from_value(vv)
  assert_eq(vec2, vec)
}

///|
test "row subscript, iterators, float and vector accessors" {
  let vec : FixedArray[Float] = [Float::from_double(0.5), Float::from_int(1)]
  let f = Float::from_double(2.5)
  let row : @moondb.Row = {
    columns: ["score", "emb"],
    values: [@moondb.Value::Float(f), @moondb.Value::Vector(vec)],
  }
  assert_eq(row[0], @moondb.Value::Float(f))
  assert_eq(row.float(0), f)
  assert_eq(row.float_by("score"), f)
  assert_eq(row.vector(1), vec)
  assert_eq(row.vector_by("emb"), vec)
  assert_eq(row.iter().collect().length(), 2)
  let mut seen = 0
  for k, _v in row.iter2() {
    if k == "score" || k == "emb" {
      seen += 1
    }
  }
  assert_eq(seen, 2)
}

///|
test "open DialectSpec presets, custom spec, and rewrite_named_spec" {
  let trino = @moondb.DialectSpec::custom(
    "trino",
    placeholder_style=@moondb.PlaceholderStyle::Custom("$p"),
    supports_vector=true,
    supports_pipeline=true,
  )
  assert_eq(trino.placeholder(1), "$p1")
  assert_eq(trino.placeholder(3), "$p3")
  assert_true(trino.supports_vector)
  assert_true(trino.supports_pipeline)
  let q = @moondb.rewrite_named_spec(
    "SELECT * FROM t WHERE a = :x AND b = :y AND c = :x", trino,
  )
  assert_eq(q.sql, "SELECT * FROM t WHERE a = $p1 AND b = $p2 AND c = $p1")
  assert_eq(q.slots, ["x", "y"])

  assert_eq(
    @moondb.DialectSpec::by_name("cockroachdb"),
    Some(@moondb.cockroach_spec),
  )
  assert_eq(@moondb.DialectSpec::by_name("tidb"), Some(@moondb.tidb_spec))
  assert_eq(@moondb.sqlserver_spec.savepoint_begin, "SAVE TRANSACTION ")
}

///|
test "savepoint templates work for sqlserver SAVE TRANSACTION" {
  let db = @moondb.MockDriver::new(spec=@moondb.sqlserver_spec)
  let tx = @moondb.Txn::new(db)
  tx.run_with(@moondb.TxOptions::snapshot(), fn(outer) raise @moondb.DbError {
    outer.driver().execute("INSERT INTO t VALUES (?)", [@moondb.Value::Int(1)])
    |> ignore
    outer.run(fn(inner) raise @moondb.DbError {
      inner
      .driver()
      .execute("INSERT INTO t VALUES (?)", [@moondb.Value::Int(2)])
      |> ignore
      raise @moondb.DbError::QueryError("rollback inner")
    }) catch {
      _ => ()
    }
  })
  assert_eq(db.row_count(), 1)
}

///|
test "cursor config, columns, fetch_many, and cursor_iter" {
  let cfg = @moondb.CursorConfig::new(
    fetch_size=10,
    low_watermark=2,
    high_watermark=8,
  )
  assert_eq(cfg.high_watermark, 8)
  let rows : Array[@moondb.Row] = [
    { columns: ["id"], values: [@moondb.Value::Int(1)], },
    { columns: ["id"], values: [@moondb.Value::Int(2)], },
    { columns: ["id"], values: [@moondb.Value::Int(3)], },
  ]
  let cur = @moondb.ArrayCursor::new(rows)
  assert_eq(cur.columns(), ["id"])
  let batch = cur.fetch_many(2)
  assert_eq(batch.length(), 2)
  let rest = @moondb.cursor_iter(cur).collect()
  assert_eq(rest.length(), 1)
  assert_eq(rest[0].int(0), 3)
}

///|
test "bounded LRU StmtCache evicts oldest and tracks hit rate" {
  let cache : @moondb.StmtCache[Int32] = @moondb.StmtCache::new(capacity=2)
  assert_eq(cache.put("SELECT 1", 10), None)
  assert_eq(cache.put("SELECT 2", 20), None)
  // Touch SELECT 1 so SELECT 2 becomes least-recently-used.
  assert_eq(cache.get("SELECT 1"), Some(10))
  assert_eq(cache.get("SELECT 9"), None)
  // Inserting SELECT 3 must evict SELECT 2 (20).
  assert_eq(cache.put("SELECT 3", 30), Some(20))
  assert_eq(cache.len(), 2)
  assert_eq(cache.evictions(), 1L)
  assert_eq(cache.get("SELECT 2"), None)
  assert_eq(cache.invalidate("SELECT 1"), Some(10))
  assert_eq(cache.len(), 1)
  assert_true(cache.hit_rate() > 0.0)
  let leftover = cache.clear()
  assert_eq(leftover, [30])
  assert_true(cache.is_empty())
}

///|
test "bulk ingest batch and columnar paths" {
  let db = @moondb.MockDriver::new()
  let ingest = db.bulk_ingest()
  ingest.write_batch([[@moondb.Value::Int(1)], [@moondb.Value::Int(2)]])
  ingest.write_columns(["c0", "c1"], [
    [@moondb.Value::Int(3), @moondb.Value::Int(4)],
    [@moondb.Value::Text("a"), @moondb.Value::Text("b")],
  ])
  let res = ingest.finish()
  assert_eq(res.rows_affected, 4L)
  assert_eq(db.row_count(), 4)
}

///|
test "copy stream decoder enforces max_row_bytes" {
  let opts = @moondb.CopyOptions::csv(max_row_bytes=8)
  let dec = @moondb.CopyStreamDecoder::new(options=opts)
  let failed = try {
    dec.push(b"id,name\n1,very-long-payload\n") |> ignore
    false
  } catch {
    @moondb.DbError::Server(d) => d.sqlstate == Some("54000")
    _ => false
  }
  assert_true(failed)
}

///|
test "sql commenter sorts keys and prevents early comment close" {
  let out = @moondb.append_sql_comment("SELECT 1", [
    ("traceparent", "00-*/; DROP TABLE u;--"),
    ("db_driver", "moondb"),
  ])
  assert_true(out.has_prefix("SELECT 1 /*db_driver='moondb',traceparent='"))
  assert_true(out.has_suffix("*/"))
  // Ensure the closing delimiter appears exactly once (at the very end).
  let body = out[11:out.length() - 2].to_owned()
  assert_false(body.contains("*/"))
  assert_false(body.contains("/*"))
}

///|
test "pool config resolves via moonknob three-layer merge" {
  let preset = @moondb.PoolConfig::resolve(
    min_idle=2,
    max_size=12,
    stmt_cache_capacity=32,
  )
  let overridden = @moondb.PoolConfig::resolve(
    config=preset,
    max_size=24,
    max_row_bytes=4096,
  )
  assert_eq(overridden.min_idle, 2)
  assert_eq(overridden.max_size, 24)
  assert_eq(overridden.limits.stmt_cache_capacity, 32)
  assert_eq(overridden.limits.max_row_bytes, 4096)
}
