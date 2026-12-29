// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "the version sentence names the server behind the MySQL handshake" {
  // TiDB puts a MySQL version in front for old clients, so the string has to be read
  // rather than trusted in its first word.
  assert_true(
    @moontidb.Server::from_version("8.0.11-TiDB-v8.5.0-serverless") ==
    @moontidb.Server::Tidb,
  )
  assert_true(
    @moontidb.Server::from_version("10.11.6-MariaDB-0+deb12u1") ==
    @moontidb.Server::Mariadb,
  )
  assert_true(
    @moontidb.Server::from_version("8.0.36") == @moontidb.Server::Mysql,
  )
}

///|
test "the two servers share a dialect and differ in one capability" {
  let mysql = @moontidb.capabilities_for(@moontidb.Server::Mysql)
  let tidb = @moontidb.capabilities_for(@moontidb.Server::Tidb)
  assert_eq(mysql.dialect, @moondb.Dialect::Mysql)
  assert_eq(tidb.dialect, @moondb.Dialect::Mysql)
  // A stored procedure that returns a result set cannot be created on TiDB, so the
  // multi-result-set path is empty there; everything else the driver offers holds.
  assert_true(mysql.multiple_result_sets)
  assert_false(tidb.multiple_result_sets)
  assert_true(tidb.prepared_statements)
  assert_true(tidb.savepoints)
  assert_eq(tidb.count(), mysql.count() - 1)
  assert_eq(@moontidb.Server::Tidb.name(), "tidb")
}

///|
test "tidb_spec describes open capabilities and backtick quoting" {
  let spec = @moontidb.tidb_spec
  assert_eq(spec.name, "tidb")
  assert_true(spec.supports_vector)
  assert_false(spec.supports_returning)
  assert_true(spec.supports_savepoints)
  assert_true(spec.backslash_escapes)
  assert_true(spec.hash_line_comments)
  assert_eq(spec.quote_ident("my`col"), "`my``col`")
}

///|
test "txn mode helpers and tx option SQL rendering" {
  assert_eq(@moontidb.TxnMode::Pessimistic.sql_name(), "pessimistic")
  assert_eq(@moontidb.TxnMode::Optimistic.begin_sql(), "BEGIN OPTIMISTIC")
  assert_eq(
    @moontidb.TxnMode::Pessimistic.set_sql(),
    "SET @@tidb_txn_mode = 'pessimistic'",
  )
  assert_true(
    @moontidb.TxnMode::parse(" OPTIMISTIC ") ==
    Some(@moontidb.TxnMode::Optimistic),
  )
  assert_true(@moontidb.TxnMode::parse("unknown") is None)
  let default_stmts = @moontidb.tidb_tx_statements(
    @moondb.TxOptions::default(),
    mode=@moontidb.TxnMode::Optimistic,
  )
  assert_eq(default_stmts, ["BEGIN OPTIMISTIC"])
  let ro_stmts = @moontidb.tidb_tx_statements(
    @moondb.TxOptions::read_only(
      isolation=@moondb.IsolationLevel::ReadCommitted,
    ),
  )
  assert_eq(ro_stmts, [
    "SET TRANSACTION ISOLATION LEVEL READ COMMITTED", "START TRANSACTION READ ONLY",
  ])
  let snap_stmts = @moontidb.tidb_tx_statements(@moondb.TxOptions::snapshot())
  assert_eq(snap_stmts, [
    "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ", "BEGIN PESSIMISTIC",
  ])
}

///|
test "AS OF TIMESTAMP snapshot SQL generation and injection guard" {
  assert_eq(
    @moontidb.as_of_snapshot_sql("2026-01-01 12:00:00"),
    "SET @@tidb_snapshot = '2026-01-01 12:00:00'",
  )
  assert_eq(@moontidb.clear_snapshot_sql(), "SET @@tidb_snapshot = ''")
  assert_eq(
    @moontidb.as_of_select_sql(
      "orders",
      "2026-01-01 12:00:00",
      columns=["id", "total"],
      where_clause="status = 'paid'",
    ),
    "SELECT `id`, `total` FROM `orders` AS OF TIMESTAMP '2026-01-01 12:00:00' WHERE status = 'paid'",
  )
  let mut rejected = false
  try
    @moontidb.validate_as_of_timestamp("2026-01-01'; DROP TABLE orders; --")
    |> ignore
  catch {
    @moondb.DbError::QueryError(_) => rejected = true
    _ => ()
  }
  assert_true(rejected)
}

///|
test "vector encode, decode, search SQL, and cosine distance" {
  let v : FixedArray[Float] = [1.0, 2.5, -0.25]
  let encoded = @moontidb.encode_vector(v)
  let decoded = @moontidb.decode_vector(encoded)
  assert_eq(decoded.length(), 3)
  assert_eq(decoded[0], 1.0)
  assert_eq(decoded[1], 2.5)
  assert_eq(decoded[2], -0.25)
  assert_eq(@moontidb.decode_vector_value(@moondb.Value::Vector(v)), v)
  assert_eq(
    @moontidb.decode_vector_value(
      @moondb.Value::Array([
        @moondb.Value::Float(1.0),
        @moondb.Value::Double(2.5),
        @moondb.Value::Int(0),
      ]),
    ),
    [1.0, 2.5, 0.0],
  )
  assert_eq(@moontidb.vector_column_type(1536), "VECTOR(1536)")
  assert_eq(
    @moontidb.vector_search_sql(
      "docs",
      "emb",
      [1.0, 0.0, 0.0],
      metric=@moontidb.VectorMetric::Cosine,
      limit=5,
      select_columns=["id"],
    ),
    "SELECT `id`, VEC_COSINE_DISTANCE(`emb`, '[1,0,0]') AS distance FROM `docs` ORDER BY distance ASC LIMIT 5",
  )
  let d_same = @moontidb.cosine_distance([1.0, 2.0, 3.0], [1.0, 2.0, 3.0])
  assert_true(d_same.abs() < 1.0e-6)
  let d_ortho = @moontidb.cosine_distance([1.0, 0.0, 0.0], [0.0, 1.0, 0.0])
  assert_true((d_ortho - 1.0).abs() < 1.0e-6)
}

///|
test "normalize_param and build_batch_insert_sql" {
  let vec_val = @moondb.Value::Vector([1.0, 0.0, 0.5])
  assert_eq(
    @moontidb.normalize_param(vec_val),
    @moondb.Value::Text("[1,0,0.5]"),
  )
  assert_eq(
    @moontidb.normalize_param(@moondb.Value::Float(1.5)),
    @moondb.Value::Float(1.5),
  )
  assert_eq(
    @moontidb.build_batch_insert_sql("docs", ["id", "emb"], 2),
    "INSERT INTO `docs` (`id`, `emb`) VALUES (?, ?), (?, ?)",
  )
}
