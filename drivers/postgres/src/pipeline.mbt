// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// PostgreSQL v3 extended-query pipeline mode batching and sync state machine.

///|
/// Current lifecycle state of a [`PgPipeline`].
#derive(Eq, Debug)
pub enum PipelineStatus {
  Idle
  Queued
  Syncing
  Aborted
}

///|
/// One queued item inside a [`PgPipeline`].
pub enum PipelineOp {
  Query(String, Array[Value])
  Execute(String, Array[Value])
  Sync
}

///|
/// Decoded outcome for a single queued `Query` or `Execute` in FIFO order.
pub enum PipelineOutcome {
  Rows(Array[Row], String)
  Exec(ExecResult)
  Error(DbError)
  Skipped
}

///|
/// Pure PostgreSQL v3 extended-query pipeline state machine.
pub struct PgPipeline {
  pending_ops : Array[PipelineOp]
  in_flight : Array[PipelineOp]
  completed : Array[PipelineOutcome]
  mut status : PipelineStatus
  mut aborted : Bool
  mut cur_names : Array[String]
  mut cur_oids : Array[Int32]
  mut cur_rows : Array[Row]
  vector_oid : Int32
  mut total_queued : Int64
  mut total_synced : Int64
}

///|
/// Create a new empty pipeline in the `Idle` state.
pub fn PgPipeline::new(vector_oid~ : Int32 = 0) -> PgPipeline {
  {
    pending_ops: [],
    in_flight: [],
    completed: [],
    status: PipelineStatus::Idle,
    aborted: false,
    cur_names: [],
    cur_oids: [],
    cur_rows: [],
    vector_oid,
    total_queued: 0L,
    total_synced: 0L,
  }
}

///|
pub fn PgPipeline::status(self : PgPipeline) -> PipelineStatus {
  self.status
}

///|
pub fn PgPipeline::pending(self : PgPipeline) -> Int32 {
  self.pending_ops.length()
}

///|
pub fn PgPipeline::in_flight_count(self : PgPipeline) -> Int32 {
  self.in_flight.length()
}

///|
pub fn PgPipeline::total_queued(self : PgPipeline) -> Int64 {
  self.total_queued
}

///|
pub fn PgPipeline::total_synced(self : PgPipeline) -> Int64 {
  self.total_synced
}

///|
fn translate_pipeline_sql(sql : String) -> String raise DbError {
  let named = @moondb.rewrite_named_spec(sql, @moondb.postgres_spec)
  if named.slots.is_empty() {
    translate_placeholders(sql)
  } else {
    named.sql
  }
}

///|
/// Queue a parameterized query that collects rows and its command tag.
pub fn PgPipeline::queue_query(
  self : PgPipeline,
  sql : String,
  params : Array[Value],
) -> Unit raise DbError {
  let translated = translate_pipeline_sql(sql)
  self.pending_ops.push(PipelineOp::Query(translated, params.copy()))
  self.total_queued += 1L
  if self.status == PipelineStatus::Idle {
    self.status = PipelineStatus::Queued
  }
}

///|
/// Queue a parameterized non-row statement that reports `ExecResult`.
pub fn PgPipeline::queue_execute(
  self : PgPipeline,
  sql : String,
  params : Array[Value],
) -> Unit raise DbError {
  let translated = translate_pipeline_sql(sql)
  self.pending_ops.push(PipelineOp::Execute(translated, params.copy()))
  self.total_queued += 1L
  if self.status == PipelineStatus::Idle {
    self.status = PipelineStatus::Queued
  }
}

///|
/// Queue an explicit `Sync` barrier (`'S'`) to delimit an error-recovery window.
pub fn PgPipeline::queue_sync(self : PgPipeline) -> Unit {
  self.pending_ops.push(PipelineOp::Sync)
  if self.status == PipelineStatus::Idle {
    self.status = PipelineStatus::Queued
  }
}

///|
/// Drain all pending operations into `in_flight` and encode them into a single
/// contiguous PostgreSQL v3 wire buffer.
pub fn PgPipeline::encode_batch(self : PgPipeline) -> Bytes {
  if self.pending_ops.is_empty() {
    return b""
  }
  let buf = Buffer()
  let mut saw_sync = false
  for op in self.pending_ops {
    match op {
      PipelineOp::Query(sql, params) => {
        buf.write_bytesview(build_parse(sql)[:])
        buf.write_bytesview(build_bind(params)[:])
        buf.write_bytesview(build_describe_portal()[:])
        buf.write_bytesview(build_execute()[:])
      }
      PipelineOp::Execute(sql, params) => {
        buf.write_bytesview(build_parse(sql)[:])
        buf.write_bytesview(build_bind(params)[:])
        buf.write_bytesview(build_execute()[:])
      }
      PipelineOp::Sync => {
        buf.write_bytesview(build_sync()[:])
        saw_sync = true
      }
    }
    self.in_flight.push(op)
  }
  self.pending_ops.clear()
  if saw_sync && !self.aborted {
    self.status = PipelineStatus::Syncing
  }
  buf.to_bytes()
}

///|
fn PgPipeline::pop_head(self : PgPipeline) -> PipelineOp? {
  if self.in_flight.is_empty() {
    return None
  }
  let head = self.in_flight.remove(0)
  self.cur_names = []
  self.cur_oids = []
  self.cur_rows = []
  Some(head)
}

///|
fn PgPipeline::emit(
  self : PgPipeline,
  out : Array[PipelineOutcome],
  item : PipelineOutcome,
) -> Unit {
  self.completed.push(item)
  out.push(item)
}

///|
fn PgPipeline::refresh_status(self : PgPipeline) -> Unit {
  if self.aborted {
    self.status = PipelineStatus::Aborted
    return
  }
  if !self.in_flight.is_empty() {
    self.status = if self.in_flight
      .iter()
      .any(fn(op) { op is PipelineOp::Sync }) {
      PipelineStatus::Syncing
    } else {
      PipelineStatus::Queued
    }
  } else {
    self.status = if self.pending_ops.is_empty() {
      PipelineStatus::Idle
    } else {
      PipelineStatus::Queued
    }
  }
}

///|
/// Feed one backend message `(tag, payload)` and return finalized outcomes.
pub fn PgPipeline::feed(
  self : PgPipeline,
  tag : Int32,
  payload : Bytes,
) -> Array[PipelineOutcome] raise DbError {
  let out : Array[PipelineOutcome] = []
  match tag {
    49 | 50 | 110 | 115 => ()
    84 if !self.aborted => {
      let (names, oids) = parse_row_description(payload)
      self.cur_names = names
      self.cur_oids = oids
    }
    68 if !self.aborted => {
      let row = parse_data_row(
        payload,
        self.cur_names,
        self.cur_oids,
        vector_oid=self.vector_oid,
      )
      self.cur_rows.push(row)
    }
    67 if !self.aborted => {
      let cmd = ByteReader::new(payload).cstring()
      let rows = self.cur_rows
      match self.pop_head() {
        Some(PipelineOp::Query(_, _)) =>
          self.emit(out, PipelineOutcome::Rows(rows, cmd))
        Some(PipelineOp::Execute(_, _)) =>
          self.emit(
            out,
            PipelineOutcome::Exec({
              rows_affected: command_tag_rows(cmd),
              last_insert_id: 0L,
            }),
          )
        Some(PipelineOp::Sync) | None =>
          raise @moondb.DbError::QueryError(
            "protocol: unexpected CommandComplete in pipeline",
          )
      }
      self.refresh_status()
    }
    73 if !self.aborted => {
      match self.pop_head() {
        Some(PipelineOp::Query(_, _)) =>
          self.emit(out, PipelineOutcome::Rows([], ""))
        Some(PipelineOp::Execute(_, _)) =>
          self.emit(
            out,
            PipelineOutcome::Exec({ rows_affected: 0L, last_insert_id: 0L, }),
          )
        Some(PipelineOp::Sync) | None => ()
      }
      self.refresh_status()
    }
    69 => {
      let detail = parse_error_detail(payload)
      let err = @moondb.DbError::Server(detail)
      if !self.aborted {
        match self.pop_head() {
          Some(PipelineOp::Query(_, _)) | Some(PipelineOp::Execute(_, _)) =>
            self.emit(out, PipelineOutcome::Error(err))
          Some(PipelineOp::Sync) => self.in_flight.insert(0, PipelineOp::Sync)
          None => self.emit(out, PipelineOutcome::Error(err))
        }
        self.aborted = true
        self.status = PipelineStatus::Aborted
      }
    }
    90 => {
      while !self.in_flight.is_empty() {
        match self.pop_head() {
          Some(PipelineOp::Sync) => break
          Some(PipelineOp::Query(_, _)) | Some(PipelineOp::Execute(_, _)) =>
            self.emit(out, PipelineOutcome::Skipped)
          None => break
        }
      }
      self.aborted = false
      self.total_synced += 1L
      self.refresh_status()
    }
    _ => ()
  }
  out
}

///|
/// Return and clear all accumulated outcomes in FIFO order.
pub fn PgPipeline::take_results(self : PgPipeline) -> Array[PipelineOutcome] {
  let out = self.completed.copy()
  self.completed.clear()
  out
}

///|
/// Reset all queued, in-flight, and completed state back to `Idle`.
pub fn PgPipeline::reset(self : PgPipeline) -> Unit {
  self.pending_ops.clear()
  self.in_flight.clear()
  self.completed.clear()
  self.cur_names = []
  self.cur_oids = []
  self.cur_rows = []
  self.aborted = false
  self.status = PipelineStatus::Idle
}

///|
fn ensure_pipeline_ready(conn : PgConn) -> Unit raise DbError {
  if conn.closed {
    raise @moondb.DbError::Closed
  }
  if conn.streaming {
    raise @moondb.DbError::QueryError(
      "a query stream is still open on this connection; drain it or call close() first",
    )
  }
}

///|
/// Encode and write all pending pipeline operations without waiting for replies.
pub async fn PgPipeline::flush(
  self : PgPipeline,
  conn : PgConn,
) -> Unit raise DbError {
  ensure_pipeline_ready(conn)
  let bytes = self.encode_batch()
  if bytes.length() > 0 {
    conn.write_all(bytes)
  }
}

///|
/// Queue a trailing `Sync` (when needed), flush to `conn`, and drain replies.
pub async fn PgPipeline::sync(
  self : PgPipeline,
  conn : PgConn,
) -> Array[PipelineOutcome] raise DbError {
  ensure_pipeline_ready(conn)
  let needs_sync = if !self.pending_ops.is_empty() {
    !(self.pending_ops[self.pending_ops.length() - 1] is PipelineOp::Sync)
  } else if !self.in_flight.is_empty() {
    !(self.in_flight[self.in_flight.length() - 1] is PipelineOp::Sync)
  } else {
    false
  }
  if needs_sync {
    self.queue_sync()
  }
  self.flush(conn)
  while self.in_flight_count() > 0 {
    let (tag, payload) = conn.read_message()
    self.feed(tag, payload) |> ignore
  }
  self.take_results()
}

///|
/// Create a new [`PgPipeline`] configured with this connection's discovered
/// `pgvector` OID.
pub fn PgConn::pipeline(self : PgConn) -> PgPipeline {
  PgPipeline::new(vector_oid=self.vector_oid)
}
