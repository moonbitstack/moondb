// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// CockroachDB's reserved client-side transaction retry savepoint name.
pub let restart_savepoint : String = "cockroach_restart"

///|
/// Whether `err` is a CockroachDB serialization failure (`SQLSTATE 40001`)
/// that should be retried via `SAVEPOINT cockroach_restart`.
pub fn is_retryable_error(err : @moondb.DbError) -> Bool {
  match err.sqlstate() {
    Some(state) => state == "40001"
    None => false
  }
}

///|
/// Default exponential backoff policy for CockroachDB `40001` retries.
pub fn default_retry_backoff() -> @moonward.Backoff {
  @moonward.Backoff::new(
    base=@moondate.Span::new(millis=10L),
    factor=2.0,
    cap=@moondate.Span::new(millis=500L),
    attempts=6,
    jitter=@moonward.Jitter::Full,
  )
}

///|
/// Compute the wait duration in milliseconds before the `retry`-th retry
/// (1-based), clamped to non-negative `Int32`.
pub fn retry_delay_ms(
  backoff : @moonward.Backoff,
  retry : Int32,
  random~ : Double = 0.5,
) -> Int32 {
  let span = backoff.delay(retry, random~)
  let ms = (span.total_seconds() * 1000.0).to_int64()
  if ms <= 0L {
    0
  } else if ms > 2147483647L {
    2147483647
  } else {
    ms.to_int()
  }
}

///|
/// Run `body` inside a CockroachDB client-side retry loop using
/// `SAVEPOINT cockroach_restart`.
///
/// On `SQLSTATE 40001` raised either by `body` or by
/// `RELEASE SAVEPOINT cockroach_restart` / `COMMIT`, the transaction rolls back
/// to the restart savepoint, waits according to `backoff` (`@moonward.Backoff`),
/// and retries up to `backoff.attempts` total attempts. Non-retryable errors
/// roll back the outer transaction and re-raise immediately.
pub async fn[T] run_retryable_tx(
  conn : &@moondb.AsyncDriver,
  backoff~ : @moonward.Backoff = default_retry_backoff(),
  sleep? : async (Int32) -> Unit noraise,
  random? : (Int32) -> Double,
  body : async (&@moondb.AsyncDriver) -> T raise @moondb.DbError,
) -> T raise @moondb.DbError {
  conn.begin()
  errdefer (@async.protect_from_cancel(async fn() { rollback_quiet(conn) }) catch {
    _ => ()
  })
  conn.execute("SAVEPOINT " + restart_savepoint, []) |> ignore
  let mut made = 1
  while true {
    let outcome : Result[T, @moondb.DbError] = try {
      let value = body(conn)
      conn.execute("RELEASE SAVEPOINT " + restart_savepoint, []) |> ignore
      conn.commit()
      Ok(value)
    } catch {
      err => Err(err)
    }
    match outcome {
      Ok(value) => return value
      Err(err) =>
        if is_retryable_error(err) && backoff.more(made) {
          conn.execute("ROLLBACK TO SAVEPOINT " + restart_savepoint, [])
          |> ignore
          let draw = match random {
            Some(f) => f(made)
            None => 0.5
          }
          let delay_ms = retry_delay_ms(backoff, made, random=draw)
          match sleep {
            Some(wait) => wait(delay_ms)
            None => if delay_ms > 0 { @async.sleep(delay_ms) }
          }
          made += 1
        } else {
          raise err
        }
    }
  }
  raise @moondb.DbError::QueryError("unreachable retry loop termination")
}
