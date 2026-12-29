// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Fixed-ceiling synchronous connection pool over any `@moondb.Driver`.
/// Delegates slot accounting, lifetime tracking, and ward protection to
/// `@moonpool`, adding opening, closing, probing, resetting, and `Observer` hooks.
struct Pool[D] {
  make : () -> D raise @moondb.DbError
  books : @moonpool.Pool[D]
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
  reset : ((D) -> Unit raise @moondb.DbError)?
  observer : &@moondb.Observer
  mut closed : Bool
}

///|
/// Build a pool whose connections come from `make`.
///
/// * `max_size` caps how many connections may be open at once (in use plus idle);
///   it defaults to 10, the ceiling Go's `database/sql` uses out of the box, and
///   must be positive.
/// * `max_lifetime_ms` retires a connection older than this many milliseconds on
///   acquire (`0`, the default, means no age limit). Enforcing it requires a real
///   `clock`; with the default clock every connection reads as age `0`.
/// * `pre_ping` turns on the [`Driver::ping`] health probe before an idle
///   connection is reused (off by default).
/// * `acquire_timeout_ms` records the wait budget for an exhausted acquire; `0`
///   (the default) means "fail immediately". In this synchronous pool the wait is
///   always degenerate (see the type doc), so the value serves the error message
///   and an async layer above.
/// * `clock` returns a monotonically non-decreasing millisecond reading and exists
///   so `max_lifetime` is testable and portable; it defaults to a constant `0`,
///   which disables age-based retirement.
/// * `ward` is moonpool's, none by default. A ward that times anything needs a
///   real `clock`.
/// * `rand` draws from `[0, 1)` for the ward's breaker and backoff jitter; without
///   it the pool draws from a system-seeded generator.
/// * `cpu` reads the processor load in thousandths for the ward's shedder; without
///   it the load reads as zero and the shedder never sheds.
pub fn[D] Pool::new(
  make : () -> D raise @moondb.DbError,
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
  reset? : (D) -> Unit raise @moondb.DbError,
  observer? : &@moondb.Observer,
  rand? : () -> Double,
  cpu? : () -> Int32,
) -> Pool[D] raise @moondb.DbError {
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
  let keep = if max_idle_time_ms > 0L {
    @moondate.Span::new(millis=max_idle_time_ms)
  } else {
    @moonpool.forever
  }
  let limits = @moonpool.Limits::new(
    size=max_size + overflow,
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
/// How many connections are currently idle (checked in and reusable).
pub fn[D] Pool::idle_count(self : Pool[D]) -> Int32 {
  self.books.idle()
}

///|
/// How many connections are checked out right now. A shutdown that wants to wait for
/// borrowed connections to come home polls this after `close_all`: the close empties
/// the idle set, so what is left is exactly what is still in use.
pub fn[D] Pool::in_use_count(self : Pool[D]) -> Int32 {
  self.books.busy()
}

///|
/// How many connections the pool has open in total: those checked out plus those
/// sitting idle. Never exceeds `max_size`.
pub fn[D] Pool::open_count(self : Pool[D]) -> Int32 {
  self.books.live()
}

///|
/// The pool's ceiling on simultaneously open connections.
pub fn[D] Pool::max_size(self : Pool[D]) -> Int32 {
  self.max_size
}

///|
/// Minimum idle target configured for the pool.
pub fn[D] Pool::min_idle(self : Pool[D]) -> Int32 {
  self.min_idle
}

///|
/// Maximum idle duration in milliseconds (`0` = unlimited).
pub fn[D] Pool::max_idle_time_ms(self : Pool[D]) -> Int64 {
  self.max_idle_time_ms
}

///|
/// The configured maximum connection lifetime in milliseconds (`0` = unlimited).
pub fn[D] Pool::max_lifetime_ms(self : Pool[D]) -> Int64 {
  self.max_lifetime_ms
}

///|
/// How many connections may be opened above `max_size` when the pool is busy.
pub fn[D] Pool::overflow(self : Pool[D]) -> Int32 {
  self.overflow
}

///|
/// Whether the pre-ping health probe is enabled.
pub fn[D] Pool::pre_ping(self : Pool[D]) -> Bool {
  self.pre_ping
}

///|
/// The configured acquire wait budget in milliseconds (`0` = fail immediately).
pub fn[D] Pool::acquire_timeout_ms(self : Pool[D]) -> Int64 {
  self.acquire_timeout_ms
}

///|
/// Whether [`close_all`] has been called.
pub fn[D] Pool::is_closed(self : Pool[D]) -> Bool {
  self.closed
}

///|
/// The clock in the unit moonpool counts in.
fn[D] Pool::now(self : Pool[D]) -> Int64 {
  (self.clock)() * 1_000_000L
}

///|
/// Take a connection: reuse an idle one if the pool has a healthy, unexpired one
/// (the common path, avoiding a fresh handshake), otherwise open a new one through
/// `make` as long as the open count is below `max_size`.
///
/// An idle connection past `max_lifetime_ms`, or one that fails the [`Driver::ping`]
/// probe when `pre_ping` is on, is closed and dropped rather than handed back; the
/// pool then tries the next idle connection or opens a fresh one. Raises
/// `QueryError` if the pool is exhausted (all `max_size` connections are checked
/// out), `ConnectError` if the ward holds back or refuses a new connection, or
/// [`Closed`] if it has been closed. The caller must return the connection with
/// [`release`] — or use [`with_conn`], which does so even on error.
pub fn[D : @moondb.Driver] Pool::acquire(
  self : Pool[D],
) -> D raise @moondb.DbError {
  match self.next() {
    Ok(conn) => conn
    Err(Later(wait)) =>
      raise ConnectError(
        "new connections held back for " +
        (wait.nanos / 1_000_000L).to_string() +
        "ms",
      )
    Err(Shed) => raise ConnectError("the pool's ward refused a connection")
    Err(Full) => {
      let budget = if self.acquire_timeout_ms > 0L {
        "; wait timed out after " + self.acquire_timeout_ms.to_string() + "ms"
      } else {
        ""
      }
      raise QueryError(
        "connection pool exhausted (max_size=" +
        self.max_size.to_string() +
        ")" +
        budget,
      )
    }
  }
}

///|
/// Take a connection only if one is immediately available — an idle one or fresh
/// headroom under `max_size` — returning `None` instead of raising when the pool
/// is exhausted or its ward says no. This is the non-blocking counterpart of
/// [`acquire`], so a caller can choose to shed load or retry. Health and lifetime
/// eviction apply exactly as in `acquire`; a genuine failure while opening a fresh
/// connection (the `make` factory raising) still propagates.
pub fn[D : @moondb.Driver] Pool::try_acquire(
  self : Pool[D],
) -> D? raise @moondb.DbError {
  self.next().to_option()
}

///|
/// Why no connection could be had.
priv enum Refused {
  Full
  Later(@moondate.Span)
  Shed
}

///|
/// A healthy connection, idle or new, or why there is none.
///
/// An idle connection past `max_lifetime_ms`, or one that fails the probe when
/// `pre_ping` is on, is closed and forgotten, and the next is tried; each one closed
/// frees the room a fresh one is then opened in.
fn[D : @moondb.Driver] Pool::next(
  self : Pool[D],
) -> Result[D, Refused] raise @moondb.DbError {
  if self.closed {
    raise Closed
  }
  for ;; {
    match self.books.take(self.now(), roll=(self.roll)(), cpu=(self.cpu)()) {
      Ready(conn) =>
        if self.pre_ping && not_alive(conn) {
          conn.close()
          self.books.drop(conn)
        } else {
          self.observer.on_acquire(0L, true)
          return Ok(conn)
        }
      Stale(conn) => conn.close()
      Make => {
        // A factory that fails must give the room back, or one bad connect
        // would shrink the pool for good.
        errdefer self.books.unmade(self.now(), roll=(self.roll)())
        let conn = (self.make)()
        self.books.made(conn, self.now())
        self.observer.on_acquire(0L, false)
        return Ok(conn)
      }
      Wait => return Err(Full)
      Later(wait) => return Err(Later(wait))
      Shed => return Err(Shed)
    }
  }
}

///|
/// Return a connection to the idle set so a later [`acquire`] can reuse it,
/// preserving the birth time it was opened with so `max_lifetime` keeps counting
/// from creation rather than resetting on every checkout. A connection released
/// back into a closed pool is closed immediately rather than pooled, so no handle
/// outlives `close_all`.
pub fn[D : @moondb.Driver] Pool::release(self : Pool[D], conn : D) -> Unit {
  if self.closed {
    self.books.drop(conn)
    conn.close()
    return
  }
  // Reset before the connection is reusable: a callback that rolls back an open
  // transaction, clears session state, or fails the probe. A reset that raises
  // means the connection is not safe to hand out again, so it is closed.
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
        conn.close()
        return
      }
    }
    None => ()
  }
  // Keep the open set at the steady-state ceiling: a connection that came from
  // the overflow allowance is retired on return instead of staying open.
  if self.books.live() > self.max_size {
    self.books.drop(conn)
    conn.close()
    return
  }
  let _ = self.books.give(conn, self.now())
}

///|
/// Run `f` with a pooled connection, returning it afterwards whether `f` returns
/// or raises. This is the leak-proof way to use the pool: the `release` happens
/// on every path, so a raising query never strands a connection checked out.
pub fn[D : @moondb.Driver, R] Pool::with_conn(
  self : Pool[D],
  f : (D) -> R raise @moondb.DbError,
) -> R raise @moondb.DbError {
  let conn = self.acquire()
  defer self.release(conn)
  f(conn)
}

///|
/// Close every idle connection and mark the pool closed. Connections still
/// checked out are not touched — each is closed as it is [`release`]d back. After
/// this, `acquire` raises `Closed`. Idempotent.
///
/// This is the graceful half of a shutdown: nothing in flight is cut off. To wait
/// for the rest, poll [`in_use_count`] until it reaches zero — this pool is
/// synchronous, so the waiting belongs to whatever async layer owns it.
pub fn[D : @moondb.Driver] Pool::close_all(self : Pool[D]) -> Unit {
  for conn in self.books.close() {
    conn.close()
  }
  self.closed = true
}

///|
/// Whether a connection fails its [`Driver::ping`] health probe. Factored out so
/// the eviction test can target exactly this predicate.
fn[D : @moondb.Driver] not_alive(conn : D) -> Bool {
  !conn.ping()
}
