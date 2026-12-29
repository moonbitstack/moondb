// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
struct FakeConn {
  log : Array[String]
  mut fail_body_40001 : Int32
  mut fail_release_40001 : Int32
  fail_body_error : @moondb.DbError?
  mut begins : Int32
  mut commits : Int32
  mut rollbacks : Int32
}

///|
fn FakeConn::new(
  fail_body_40001~ : Int32 = 0,
  fail_release_40001~ : Int32 = 0,
  fail_body_error? : @moondb.DbError,
) -> FakeConn {
  {
    log: [],
    fail_body_40001,
    fail_release_40001,
    fail_body_error,
    begins: 0,
    commits: 0,
    rollbacks: 0,
  }
}

///|
fn server_err(sqlstate : String, message : String) -> @moondb.DbError {
  @moondb.DbError::Server({
    kind: @moondb.classify_sqlstate(sqlstate),
    sqlstate: Some(sqlstate),
    code: None,
    message,
    detail: None,
    hint: None,
    severity: Some("ERROR"),
  })
}

///|
impl @moondb.AsyncDriver for FakeConn with fn execute(self, sql, _params) {
  self.log.push("EXEC:" + sql)
  if sql == "RELEASE SAVEPOINT cockroach_restart" && self.fail_release_40001 > 0 {
    self.fail_release_40001 -= 1
    raise server_err("40001", "restart transaction: commit conflict")
  }
  { rows_affected: 1L, last_insert_id: 0L, }
}

///|
impl @moondb.AsyncDriver for FakeConn with fn query(self, sql, _params) {
  self.log.push("QUERY:" + sql)
  []
}

///|
impl @moondb.AsyncDriver for FakeConn with fn begin(self) {
  self.begins += 1
  self.log.push("BEGIN")
}

///|
impl @moondb.AsyncDriver for FakeConn with fn commit(self) {
  self.commits += 1
  self.log.push("COMMIT")
}

///|
impl @moondb.AsyncDriver for FakeConn with fn rollback(self) {
  self.rollbacks += 1
  self.log.push("ROLLBACK")
}

///|
impl @moondb.AsyncDriver for FakeConn with fn close(_self) {
  ()
}

///|
impl @moondb.AsyncDriver for FakeConn with fn dialect(_self) {
  @moondb.Dialect::Postgres
}

///|
impl @moondb.AsyncDriver for FakeConn with fn spec(_self) {
  @moondb.cockroach_spec
}

///|
impl @moondb.AsyncDriver for FakeConn with fn capabilities(_self) {
  @moonckdb.capabilities_for(@moonckdb.Server::Cockroach)
}

///|
test "the version sentence names the server, not the protocol" {
  assert_true(
    @moonckdb.Server::from_version(
      "CockroachDB CCL v24.3.0 (x86_64-pc-linux-gnu, built 2024/11/21 17:04:13, go1.22.8)",
    ) ==
    @moonckdb.Server::Cockroach,
  )
  assert_true(
    @moonckdb.Server::from_version(
      "PostgreSQL 16.4 on x86_64-pc-linux-gnu, compiled by gcc",
    ) ==
    @moonckdb.Server::Postgres,
  )
}

///|
test "the two servers share a dialect and differ in one capability" {
  let pg = @moonckdb.capabilities_for(@moonckdb.Server::Postgres)
  let crdb = @moonckdb.capabilities_for(@moonckdb.Server::Cockroach)
  assert_eq(pg.dialect, @moondb.Dialect::Postgres)
  assert_eq(crdb.dialect, @moondb.Dialect::Postgres)
  // LISTEN/NOTIFY is the one thing the protocol carries and the server does not.
  assert_true(pg.notifications)
  assert_false(crdb.notifications)
  assert_eq(crdb.count(), pg.count() - 1)
  // Everything else the PostgreSQL driver offers does hold on CockroachDB.
  assert_true(crdb.server_cursors)
  assert_true(crdb.streaming_copy)
  assert_true(crdb.savepoints)
  assert_true(crdb.returning)
  assert_eq(@moonckdb.Server::Cockroach.name(), "cockroachdb")
  assert_eq(
    @moonckdb.spec_for(@moonckdb.Server::Cockroach),
    @moondb.cockroach_spec,
  )
  assert_eq(
    @moonckdb.spec_for(@moonckdb.Server::Postgres),
    @moondb.postgres_spec,
  )
}

///|
test "only SQLSTATE 40001 is retryable and backoff grows deterministically" {
  assert_true(
    @moonckdb.is_retryable_error(server_err("40001", "restart transaction")),
  )
  assert_false(
    @moonckdb.is_retryable_error(server_err("23505", "duplicate key")),
  )
  assert_false(
    @moonckdb.is_retryable_error(@moondb.DbError::QueryError("40001")),
  )
  let policy = @moonward.Backoff::new(
    base=@moondate.Span::new(millis=10L),
    factor=2.0,
    cap=@moondate.Span::new(millis=100L),
    attempts=4,
    jitter=@moonward.Jitter::Rigid,
  )
  assert_eq(@moonckdb.retry_delay_ms(policy, 1), 10)
  assert_eq(@moonckdb.retry_delay_ms(policy, 2), 20)
  assert_eq(@moonckdb.retry_delay_ms(policy, 3), 40)
  assert_eq(@moonckdb.retry_delay_ms(policy, 4), 80)
  assert_eq(@moonckdb.retry_delay_ms(policy, 5), 100)
}

///|
async test "run_retryable_tx retries 40001 via SAVEPOINT cockroach_restart" {
  let conn = FakeConn::new(fail_body_40001=2)
  let waits : Array[Int32] = []
  let mut calls = 0
  let policy = @moonward.Backoff::new(
    base=@moondate.Span::new(millis=5L),
    factor=2.0,
    cap=@moondate.Span::new(millis=50L),
    attempts=4,
    jitter=@moonward.Jitter::Rigid,
  )
  let value = @moonckdb.run_retryable_tx(
    conn,
    backoff=policy,
    sleep=ms => waits.push(ms),
    _tx => {
      calls += 1
      if conn.fail_body_40001 > 0 {
        conn.fail_body_40001 -= 1
        raise server_err("40001", "write conflict")
      }
      42
    },
  )
  assert_eq(value, 42)
  assert_eq(calls, 3)
  assert_eq(waits, [5, 10])
  assert_eq(conn.begins, 1)
  assert_eq(conn.commits, 1)
  assert_eq(conn.rollbacks, 0)
  assert_eq(conn.log, [
    "BEGIN", "EXEC:SAVEPOINT cockroach_restart", "EXEC:ROLLBACK TO SAVEPOINT cockroach_restart",
    "EXEC:ROLLBACK TO SAVEPOINT cockroach_restart", "EXEC:RELEASE SAVEPOINT cockroach_restart",
    "COMMIT",
  ])
}

///|
async test "run_retryable_tx retries 40001 from RELEASE SAVEPOINT" {
  let conn = FakeConn::new(fail_release_40001=1)
  let waits : Array[Int32] = []
  let policy = @moonward.Backoff::new(
    base=@moondate.Span::new(millis=4L),
    factor=2.0,
    cap=@moondate.Span::new(millis=20L),
    attempts=3,
    jitter=@moonward.Jitter::Rigid,
  )
  let result = @moonckdb.run_retryable_tx(
    conn,
    backoff=policy,
    sleep=ms => waits.push(ms),
    _tx => "ok",
  )
  assert_eq(result, "ok")
  assert_eq(waits, [4])
  assert_eq(conn.commits, 1)
  assert_eq(conn.rollbacks, 0)
}

///|
async test "run_retryable_tx stops on non-retryable error or exhausted attempts" {
  let conn1 = FakeConn::new(fail_body_error=server_err("23505", "unique"))
  let mut got_err = false
  @moonckdb.run_retryable_tx(conn1, sleep=_ms => (), _tx => {
    match conn1.fail_body_error {
      Some(err) => raise err
      None => ()
    }
  }) catch {
    err => {
      assert_eq(err.sqlstate(), Some("23505"))
      got_err = true
    }
  }
  assert_true(got_err)
  assert_eq(conn1.commits, 0)
  assert_eq(conn1.rollbacks, 1)

  let conn2 = FakeConn::new(fail_body_40001=5)
  let policy = @moonward.Backoff::new(
    base=@moondate.Span::new(millis=1L),
    factor=2.0,
    cap=@moondate.Span::new(millis=10L),
    attempts=2,
    jitter=@moonward.Jitter::Rigid,
  )
  let mut exhausted = false
  @moonckdb.run_retryable_tx(conn2, backoff=policy, sleep=_ms => (), _tx => {
    conn2.fail_body_40001 -= 1
    raise server_err("40001", "still conflicting")
  }) catch {
    err => {
      assert_eq(err.sqlstate(), Some("40001"))
      exhausted = true
    }
  }
  assert_true(exhausted)
  assert_eq(conn2.fail_body_40001, 3)
  assert_eq(conn2.rollbacks, 1)
}

///|
async test "concurrent tasks resolve injected 40001 conflicts" {
  let policy = @moonward.Backoff::new(
    base=@moondate.Span::new(millis=1L),
    factor=2.0,
    cap=@moondate.Span::new(millis=10L),
    attempts=4,
    jitter=@moonward.Jitter::Rigid,
  )
  let mut a = 0
  let mut b = 0
  @async.with_task_group(fn(group) {
    group.spawn_bg(async fn() {
      let c = FakeConn::new(fail_body_40001=1)
      a = @moonckdb.run_retryable_tx(
        c,
        backoff=policy,
        sleep=_ms => @async.pause(),
        _tx => {
          if c.fail_body_40001 > 0 {
            c.fail_body_40001 -= 1
            raise server_err("40001", "conflict a")
          }
          1
        },
      )
    })
    group.spawn_bg(async fn() {
      let c = FakeConn::new(fail_body_40001=2)
      b = @moonckdb.run_retryable_tx(
        c,
        backoff=policy,
        sleep=_ms => @async.pause(),
        _tx => {
          if c.fail_body_40001 > 0 {
            c.fail_body_40001 -= 1
            raise server_err("40001", "conflict b")
          }
          2
        },
      )
    })
  })
  assert_eq(a + b, 3)
}

///|
async test "AS OF SYSTEM TIME validates expressions and wraps queries" {
  assert_eq(
    @moonckdb.as_of_system_time_sql("SELECT * FROM t;", "'-10s'"),
    "SELECT * FROM t AS OF SYSTEM TIME '-10s';",
  )
  assert_eq(
    @moonckdb.as_of_system_time_sql(
      "SELECT id FROM t", "follower_read_timestamp()",
    ),
    "SELECT id FROM t AS OF SYSTEM TIME follower_read_timestamp()",
  )
  let mut rejected = false
  try @moonckdb.validate_system_time("'-10s'; DROP TABLE t;") |> ignore catch {
    _ => rejected = true
  }
  assert_true(rejected)
  let conn = FakeConn::new()
  @moonckdb.query_as_of(conn, "SELECT id FROM t WHERE id = $1", [], "'-30s'")
  |> ignore
  assert_eq(conn.log, [
    "BEGIN", "EXEC:SET TRANSACTION AS OF SYSTEM TIME '-30s'", "QUERY:SELECT id FROM t WHERE id = $1",
    "COMMIT",
  ])
}
