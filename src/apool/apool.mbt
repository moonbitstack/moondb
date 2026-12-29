// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Connection pool for `@moondb.AsyncDriver` backed by `@moonpool` accounting
/// and a checkout permit semaphore.
struct AsyncPool[D] {
  make : async () -> D raise @moondb.DbError
  books : @moonpool.Pool[D]
  permits : @semaphore.Semaphore
  min_idle : Int32
  max_size : Int32
  overflow : Int32
  max_lifetime_ms : Int64
  max_idle_time_ms : Int64
  pre_ping : Bool
  acquire_timeout_ms : Int64
  clock : () -> Int64
  roll : () -> Double
  cpu : () -> Int32
  reset : (async (D) -> Unit raise @moondb.DbError)?
  observer : &@moondb.Observer
  mut closed : Bool
}

///|
/// Build an async connection pool whose connections come from `make`.
pub fn[D] AsyncPool::new(
  make : async () -> D raise @moondb.DbError,
  config? : @moondb.PoolConfig,
  min_idle? : Int32,
  max_size? : Int32,
  overflow? : Int32,
  max_lifetime_ms? : Int64,
  max_idle_time_ms? : Int64,
  pre_ping? : Bool,
  acquire_timeout_ms? : Int64,
  clock~ : () -> Int64 = fn() { 0L },
  ward~ : @moonpool.Ward = @moonpool.ward,
  reset? : async (D) -> Unit raise @moondb.DbError,
  observer? : &@moondb.Observer,
  rand? : () -> Double,
  cpu? : () -> Int32,
) -> AsyncPool[D] raise @moondb.DbError {
  let cfg = @moondb.PoolConfig::resolve(
    config?,
    min_idle?,
    max_size?,
    overflow?,
    max_lifetime_ms?,
    max_idle_time_ms?,
    pre_ping?,
    acquire_timeout_ms?,
  )
  let max_size = cfg.max_size
  let overflow = cfg.overflow
  let min_idle = cfg.min_idle
  let max_lifetime_ms = cfg.max_lifetime_ms
  let max_idle_time_ms = cfg.max_idle_time_ms
  let pre_ping = cfg.pre_ping
  let acquire_timeout_ms = cfg.acquire_timeout_ms
  if max_size <= 0 {
    raise QueryError(
      "pool max_size must be positive, got " + max_size.to_string(),
    )
  }
  if min_idle < 0 || min_idle > max_size {
    raise QueryError("pool min_idle must be in 0..=max_size")
  }
  if overflow < 0 {
    raise QueryError("pool overflow must not be negative")
  }
  if max_lifetime_ms < 0L {
    raise QueryError("pool max_lifetime_ms must not be negative")
  }
  if max_idle_time_ms < 0L {
    raise QueryError("pool max_idle_time_ms must not be negative")
  }
  if acquire_timeout_ms < 0L {
    raise QueryError("pool acquire_timeout_ms must not be negative")
  }
  let capacity = max_size + overflow
  let keep = if max_idle_time_ms > 0L {
    @moondate.Span::new(millis=max_idle_time_ms)
  } else {
    @moonpool.forever
  }
  let limits = @moonpool.Limits::new(
    size=capacity,
    idle=0,
    keep~,
    life=@moondate.Span::new(millis=max_lifetime_ms),
  )
  let roll = match rand {
    Some(f) => f
    None => {
      let src = @random.Rand()
      () => src.double()
    }
  }
  let obs : &@moondb.Observer = match observer {
    Some(o) => o
    None => @moondb.NoopObserver::new()
  }
  {
    make,
    books: @moonpool.Pool::new(limits~, ward~),
    permits: @semaphore.Semaphore::Semaphore(capacity, initial_value=capacity),
    min_idle,
    max_size,
    overflow,
    max_lifetime_ms,
    max_idle_time_ms,
    pre_ping,
    acquire_timeout_ms,
    clock,
    roll,
    cpu: cpu.unwrap_or(fn() { 0 }),
    reset,
    observer: obs,
    closed: false,
  }
}

///|
/// How many connections are idle and reusable right now.
pub fn[D] AsyncPool::idle_count(self : AsyncPool[D]) -> Int32 {
  self.books.idle()
}

///|
/// How many connections are lent out right now.
pub fn[D] AsyncPool::in_use_count(self : AsyncPool[D]) -> Int32 {
  self.books.busy()
}

///|
/// How many connections the pool has open: lent plus idle.
pub fn[D] AsyncPool::open_count(self : AsyncPool[D]) -> Int32 {
  self.books.live()
}

///|
/// The steady-state ceiling on open connections.
pub fn[D] AsyncPool::max_size(self : AsyncPool[D]) -> Int32 {
  self.max_size
}

///|
/// How many connections may be opened above `max_size` while the pool is busy.
pub fn[D] AsyncPool::overflow(self : AsyncPool[D]) -> Int32 {
  self.overflow
}

///|
/// The hard ceiling on concurrent checkouts: `max_size + overflow`.
pub fn[D] AsyncPool::capacity(self : AsyncPool[D]) -> Int32 {
  self.max_size + self.overflow
}

///|
/// Minimum idle target configured for the pool.
pub fn[D] AsyncPool::min_idle(self : AsyncPool[D]) -> Int32 {
  self.min_idle
}

///|
/// Maximum idle duration in milliseconds (`0` = unlimited).
pub fn[D] AsyncPool::max_idle_time_ms(self : AsyncPool[D]) -> Int64 {
  self.max_idle_time_ms
}

///|
/// The configured connection lifetime in milliseconds (`0` = unlimited).
pub fn[D] AsyncPool::max_lifetime_ms(self : AsyncPool[D]) -> Int64 {
  self.max_lifetime_ms
}

///|
/// Whether the pre-ping probe is enabled.
pub fn[D] AsyncPool::pre_ping(self : AsyncPool[D]) -> Bool {
  self.pre_ping
}

///|
/// How long an acquire may wait for a permit in milliseconds (`0` = no limit).
pub fn[D] AsyncPool::acquire_timeout_ms(self : AsyncPool[D]) -> Int64 {
  self.acquire_timeout_ms
}

///|
/// Whether [`close_all`] has been called.
pub fn[D] AsyncPool::is_closed(self : AsyncPool[D]) -> Bool {
  self.closed
}

///|
/// The clock in the unit moonpool counts in.
fn[D] AsyncPool::now(self : AsyncPool[D]) -> Int64 {
  (self.clock)() * 1_000_000L
}

///|
/// Take a connection, waiting for one if the pool is at capacity.
///
/// The wait is real: the calling task parks on the permit and other tasks in the
/// loop keep running, so a connection released by another task wakes this one. With
/// `acquire_timeout_ms` set, a wait longer than the budget raises `QueryError`.
///
/// An idle connection past `max_lifetime_ms`, or one that fails the
/// [`AsyncDriver::ping`] probe under `pre_ping`, is closed and skipped rather than
/// handed back — in both cases the slot is refilled, so a stale connection does not
/// shrink the pool. Raises [`Closed`] if the pool has been closed, `ConnectError` if
/// the ward holds back or refuses a new connection, and whatever `make` raised if
/// opening a fresh connection fails.
///
/// Return the connection with [`release`] — or use [`with_conn`], which does so on
/// every path.
pub async fn[D : @moondb.AsyncDriver] AsyncPool::acquire(
  self : AsyncPool[D],
) -> D raise @moondb.DbError {
  if self.closed {
    raise Closed
  }
  self.await_permit()
  // From here the permit is held: every path that does not hand a connection to the
  // caller must give it back, or the pool would shrink by one connection for good.
  errdefer self.permits.release()
  self.draw()
}

///|
/// Take a connection only if the pool is not at capacity, returning `None` instead
/// of waiting. This is the load-shedding counterpart of [`acquire`]: a caller that
/// would rather refuse work than queue can pick its own answer. Health and lifetime
/// eviction apply exactly as in `acquire`, and a genuine failure while opening a
/// fresh connection still propagates.
pub async fn[D : @moondb.AsyncDriver] AsyncPool::try_acquire(
  self : AsyncPool[D],
) -> D? raise @moondb.DbError {
  if self.closed {
    raise Closed
  }
  if !self.permits.try_acquire() {
    return None
  }
  errdefer self.permits.release()
  let conn = self.draw()
  Some(conn)
}

///|
/// Wait for a checkout permit, honouring `acquire_timeout_ms`.
async fn[D] AsyncPool::await_permit(
  self : AsyncPool[D],
) -> Unit raise @moondb.DbError {
  if self.acquire_timeout_ms <= 0L {
    self.permits.acquire()
    return
  }
  let budget = self.acquire_timeout_ms.to_int()
  let got : Bool? = @async.with_timeout_opt(budget, () => {
    self.permits.acquire()
    true
  }) catch {
    // A cancelled timer is indistinguishable from an expired budget here: either
    // way no permit arrived in time.
    _ => None
  }
  match got {
    Some(_) => ()
    None =>
      raise QueryError(
        "connection pool exhausted (max_size=" +
        self.max_size.to_string() +
        ", overflow=" +
        self.overflow.to_string() +
        "); wait timed out after " +
        self.acquire_timeout_ms.to_string() +
        "ms",
      )
  }
}

///|
/// Pick a healthy connection out of moonpool's bookkeeping, opening one if there is
/// room. The permit has already been taken by the caller, so `Wait` here means the
/// accounting and the permits disagree — report it as exhaustion rather than spin.
async fn[D : @moondb.AsyncDriver] AsyncPool::draw(
  self : AsyncPool[D],
) -> D raise @moondb.DbError {
  for ;; {
    match self.books.take(self.now(), roll=(self.roll)(), cpu=(self.cpu)()) {
      Ready(conn) =>
        if self.pre_ping && !probe(conn) {
          shut(conn)
          self.books.drop(conn)
        } else {
          self.observer.on_acquire(0L, true)
          return conn
        }
      Stale(conn) => shut(conn)
      Make => {
        errdefer self.books.unmade(self.now(), roll=(self.roll)())
        let conn = (self.make)()
        self.books.made(conn, self.now())
        self.observer.on_acquire(0L, false)
        return conn
      }
      Wait =>
        raise QueryError(
          "connection pool exhausted (max_size=" +
          self.max_size.to_string() +
          ")",
        )
      Later(wait) =>
        raise ConnectError(
          "new connections held back for " +
          (wait.nanos / 1_000_000L).to_string() +
          "ms",
        )
      Shed => raise ConnectError("the pool's ward refused a connection")
    }
  }
}

///|
/// Return a connection so a later [`acquire`] can reuse it, and wake one waiter.
///
/// The reset hook runs first; under `overflow`, a connection that pushed the open
/// set above `max_size` is closed instead of idled so the pool settles back to its
/// steady-state size. A connection returned to a closed pool is closed immediately,
/// so no handle outlives [`close_all`]. Every path releases the permit exactly once.
pub async fn[D : @moondb.AsyncDriver] AsyncPool::release(
  self : AsyncPool[D],
  conn : D,
) -> Unit noraise {
  defer self.permits.release()
  if self.closed {
    self.books.drop(conn)
    shut(conn)
    return
  }
  match self.reset {
    Some(f) => {
      let ok = try {
        f(conn)
        true
      } catch {
        _ => false
      }
      if !ok {
        self.books.drop(conn)
        shut(conn)
        return
      }
    }
    None => ()
  }
  if self.books.live() > self.max_size {
    self.books.drop(conn)
    shut(conn)
    return
  }
  let _ = self.books.give(conn, self.now())
}

///|
/// Run `f` with a pooled connection and return that connection afterwards, whether
/// `f` returns or raises. This is the leak-proof way to use the pool.
pub async fn[D : @moondb.AsyncDriver, R] AsyncPool::with_conn(
  self : AsyncPool[D],
  f : async (D) -> R raise @moondb.DbError,
) -> R raise @moondb.DbError {
  let conn = self.acquire()
  // `defer` cannot wrap an await, so the outcome is carried out of the body and the
  // connection is released before the error is re-raised.
  let outcome = Ok(f(conn)) catch { e => Err(e) }
  self.release(conn)
  match outcome {
    Ok(value) => value
    Err(e) => raise e
  }
}

///|
/// Close every idle connection and mark the pool closed. Connections still lent out
/// are not cut off — each closes as it is [`release`]d back — so this is the graceful
/// half of a shutdown. After this, `acquire` raises [`Closed`]. Idempotent.
pub async fn[D : @moondb.AsyncDriver] AsyncPool::close_all(
  self : AsyncPool[D],
) -> Unit noraise {
  for conn in self.books.close() {
    shut(conn)
  }
  self.closed = true
}

///|
/// Whether a connection passes its liveness probe. [`AsyncDriver::ping`] reports a
/// broken connection as `false` rather than raising, but its signature leaves the
/// error type open, so a raise is swallowed into the same "unhealthy" verdict.
async fn[D : @moondb.AsyncDriver] probe(conn : D) -> Bool noraise {
  conn.ping() catch {
    _ => false
  }
}

///|
/// Close a connection, ignoring failure: [`AsyncDriver::close`] is best-effort and
/// idempotent, so a socket already gone is not an error the pool should surface.
async fn[D : @moondb.AsyncDriver] shut(conn : D) -> Unit noraise {
  conn.close() catch {
    _ => ()
  }
}
