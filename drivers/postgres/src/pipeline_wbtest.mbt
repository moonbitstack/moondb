// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn pipeline_error_payload(sqlstate : String, message : String) -> Bytes {
  let w = MsgWriter::new()
  w.byte(b'S')
  w.cstring("ERROR")
  w.byte(b'C')
  w.cstring(sqlstate)
  w.byte(b'M')
  w.cstring(message)
  w.byte(0)
  w.to_bytes()
}

///|
fn pipeline_command_payload(tag : String) -> Bytes {
  let w = MsgWriter::new()
  w.cstring(tag)
  w.to_bytes()
}

///|
test "PgPipeline pure FIFO ordering for 50 mixed query/execute ops" {
  let pipe = PgPipeline::new()
  assert_eq(pipe.status(), PipelineStatus::Idle)
  for i = 0; i < 50; i = i + 1 {
    if i % 2 == 0 {
      pipe.queue_query("SELECT $1", [@moondb.Value::Int(i)])
    } else {
      pipe.queue_execute("INSERT INTO t(id) VALUES ($1)", [
        @moondb.Value::Int(i),
      ])
    }
  }
  pipe.queue_sync()
  assert_eq(pipe.pending(), 51)
  assert_eq(pipe.total_queued(), 50L)
  let wire = pipe.encode_batch()
  assert_true(wire.length() > 0)
  assert_eq(pipe.pending(), 0)
  assert_eq(pipe.in_flight_count(), 51)
  assert_eq(pipe.status(), PipelineStatus::Syncing)
  for i = 0; i < 50; i = i + 1 {
    pipe.feed(49, b"") |> ignore // ParseComplete
    pipe.feed(50, b"") |> ignore // BindComplete
    if i % 2 == 0 {
      let tag = "SELECT " + i.to_string()
      pipe.feed(67, pipeline_command_payload(tag)) |> ignore
    } else {
      pipe.feed(67, pipeline_command_payload("INSERT 0 1")) |> ignore
    }
  }
  pipe.feed(90, b"I") |> ignore // ReadyForQuery
  assert_eq(pipe.in_flight_count(), 0)
  assert_eq(pipe.status(), PipelineStatus::Idle)
  assert_eq(pipe.total_synced(), 1L)
  let outcomes = pipe.take_results()
  assert_eq(outcomes.length(), 50)
  for i = 0; i < 50; i = i + 1 {
    match outcomes[i] {
      PipelineOutcome::Rows(_, cmd) => assert_eq(cmd, "SELECT " + i.to_string())
      PipelineOutcome::Exec(res) => assert_eq(res.rows_affected, 1L)
      _ => fail("unexpected outcome at index " + i.to_string())
    }
  }
}

///|
test "PgPipeline aborts on error, skips until Sync, and recovers cleanly" {
  let pipe = PgPipeline::new()
  // Window 1: 3 ops, #2 fails -> #1 ok, #2 error, #3 skipped
  pipe.queue_execute("INSERT INTO t VALUES (1)", [])
  pipe.queue_execute("INSERT INTO t VALUES (2)", [])
  pipe.queue_execute("INSERT INTO t VALUES (3)", [])
  pipe.queue_sync()
  // Window 2: 1 op after recovery
  pipe.queue_execute("INSERT INTO t VALUES (4)", [])
  pipe.queue_sync()
  pipe.encode_batch() |> ignore
  assert_eq(pipe.in_flight_count(), 6)
  // Op 1 succeeds
  pipe.feed(49, b"") |> ignore
  pipe.feed(50, b"") |> ignore
  pipe.feed(67, pipeline_command_payload("INSERT 0 1")) |> ignore
  // Op 2 fails with 23505
  pipe.feed(69, pipeline_error_payload("23505", "duplicate key")) |> ignore
  assert_eq(pipe.status(), PipelineStatus::Aborted)
  // Backend skips op 3 and sends ReadyForQuery for window 1
  pipe.feed(90, b"E") |> ignore
  assert_eq(pipe.status(), PipelineStatus::Syncing)
  assert_eq(pipe.in_flight_count(), 2)
  // Window 2 runs normally after recovery
  pipe.feed(49, b"") |> ignore
  pipe.feed(50, b"") |> ignore
  pipe.feed(67, pipeline_command_payload("INSERT 0 1")) |> ignore
  pipe.feed(90, b"I") |> ignore
  assert_eq(pipe.status(), PipelineStatus::Idle)
  assert_eq(pipe.in_flight_count(), 0)
  assert_eq(pipe.total_synced(), 2L)
  let results = pipe.take_results()
  assert_eq(results.length(), 4)
  assert_true(results[0] is PipelineOutcome::Exec(_))
  match results[1] {
    PipelineOutcome::Error(@moondb.DbError::Server(d)) =>
      assert_eq(d.sqlstate, Some("23505"))
    _ => fail("expected server error at index 1")
  }
  assert_true(results[2] is PipelineOutcome::Skipped)
  assert_true(results[3] is PipelineOutcome::Exec(_))
}

///|
async test "offline: PgPipeline::sync executes round-trip over scripted wire" {
  let (conn, peer) = scripted()
  let pipe = conn.pipeline()
  pipe.queue_execute("INSERT INTO t VALUES ($1)", [@moondb.Value::Int(10)])
  pipe.queue_query("SELECT $1", [@moondb.Value::Int(20)])
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      // Op 1: P, B, E
      assert_eq(peer.request().0, 80)
      assert_eq(peer.request().0, 66)
      assert_eq(peer.request().0, 69)
      // Op 2: P, B, D, E
      assert_eq(peer.request().0, 80)
      assert_eq(peer.request().0, 66)
      assert_eq(peer.request().0, 68)
      assert_eq(peer.request().0, 69)
      // Sync
      assert_eq(peer.request().0, 83)
      // Reply for Op 1
      peer.send(srv_parse_complete())
      peer.send(srv_bind_complete())
      peer.send(srv_command("INSERT 0 1"))
      // Reply for Op 2
      peer.send(srv_parse_complete())
      peer.send(srv_bind_complete())
      peer.send(srv_command("SELECT 0"))
      // ReadyForQuery
      peer.send(srv_ready())
    })
    let outcomes = pipe.sync(conn)
    assert_eq(outcomes.length(), 2)
    match outcomes[0] {
      PipelineOutcome::Exec(res) => assert_eq(res.rows_affected, 1L)
      _ => fail("expected Exec for op 0")
    }
    match outcomes[1] {
      PipelineOutcome::Rows(rows, cmd) => {
        assert_eq(rows.length(), 0)
        assert_eq(cmd, "SELECT 0")
      }
      _ => fail("expected Rows for op 1")
    }
  })
}
