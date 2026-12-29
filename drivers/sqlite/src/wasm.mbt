// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// SQLite on the js target: the same database, the same driver, run on the official
// WebAssembly build of the engine instead of a linked amalgamation.
//
// This is `sqlite.mbt` with one structural difference — starting the engine is a promise,
// because `WebAssembly.instantiate` is — so `open` is an `async fn` and everything after it
// is the same synchronous C API the native backend calls. Both targets therefore expose one
// type with one set of methods, and a query layer written against it compiles for either;
// the only difference a caller sees is the `await`.
//
// The engine is a build fetched before the run, never part of the package: see
// `scripts/fetch_engine.sh` and `README.md`.

///|
/// A live connection to a SQLite database inside the WebAssembly engine. Open it with
/// [`SqliteDriver::open`]; it implements `@moondb.Driver`, so a query layer reaches SQLite
/// on the js target through the same calls as on native — the `open` is the one difference,
/// and only because instantiating the module is asynchronous.
///
/// The opaque `sqlite3*` is carried as its pointer in the engine's linear memory.
pub struct SqliteDriver {
  handle : Int64
  mut closed : Bool
  stmt_cache : @moondb.StmtCache[SqliteStmt]
  mut read_only_tx : Bool
  mut next_sp : Int32
}

///|
fn js_installed_and_present() -> Bool {
  js_install() |> ignore
  js_present()
}

///|
/// Instantiate the engine, once per process, and wait for it. The first connection pays for
/// the module; every later one finds it running.
async fn start_engine() -> Unit raise @moondb.DbError {
  js_install() |> ignore
  try js_boot().wait() |> ignore catch {
    e =>
      raise @moondb.DbError::ConnectError(
        "the SQLite wasm engine did not start: " + e.to_string(),
      )
  }
}

///|
/// Open (or create) the database at `path`. `":memory:"` is a private in-memory database;
/// the wasm build has no filesystem unless a VFS provides one, so a path is only useful with
/// one mounted.
pub async fn SqliteDriver::open(
  path : String,
  config? : SqliteConfig,
) -> SqliteDriver raise @moondb.DbError {
  guard js_installed_and_present() else {
    raise @moondb.DbError::ConnectError(
      "no SQLite wasm build found: run scripts/fetch_engine.sh, or point MOONSQLITE_ENGINE at the directory holding sqlite3.wasm",
    )
  }
  start_engine()
  let h = ffi_open(@utf8.encode(path))
  if h == 0L {
    raise @moondb.DbError::ConnectError("cannot open database: " + path)
  }
  let cap = match config {
    Some(c) => c.stmt_cache_capacity
    None => 64
  }
  let drv : SqliteDriver = {
    handle: h,
    closed: false,
    stmt_cache: @moondb.StmtCache::new(capacity=cap),
    read_only_tx: false,
    next_sp: 0,
  }
  match config {
    Some(c) => drv.apply_config(c)
    None => ()
  }
  drv
}

///|
/// Whether `close` has been called. Once closed, every statement raises
/// `@moondb.DbError::Closed` rather than touching the freed `sqlite3*`.
pub fn SqliteDriver::is_closed(self : SqliteDriver) -> Bool {
  self.closed
}

///|
/// Raise `Closed` if the connection has been closed.
fn SqliteDriver::ensure_open(self : SqliteDriver) -> Unit raise @moondb.DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
}

///|
/// Run a semicolon-separated script (e.g. a schema DDL block) in one call.
pub fn SqliteDriver::exec_script(
  self : SqliteDriver,
  script : String,
) -> Unit raise @moondb.DbError {
  self.ensure_open()
  let rc = ffi_exec(self.handle, @utf8.encode(script))
  if rc != 0 {
    raise_sqlite(self.handle)
  }
}

///|
fn SqliteDriver::prepare_bound(
  self : SqliteDriver,
  sql : String,
  params : Array[@moondb.Value],
) -> Int64 raise @moondb.DbError {
  self.ensure_open()
  let st = ffi_prepare(self.handle, @utf8.encode(sql))
  if st == 0L {
    raise_sqlite(self.handle)
  }
  bind_params(st, params)
  st
}

///|
fn SqliteDriver::run_txn(
  self : SqliteDriver,
  kw : String,
) -> Unit raise @moondb.DbError {
  self.ensure_open()
  let rc = ffi_exec(self.handle, @utf8.encode(kw))
  if rc != 0 {
    raise_sqlite(self.handle)
  }
}

///|
pub impl @moondb.Driver for SqliteDriver with fn execute(self, sql, params) {
  let st = self.prepare_bound(sql, params)
  let rc = ffi_step(st)
  ffi_finalize(st) |> ignore
  if rc != sqlite_done && rc != sqlite_row {
    raise_sqlite(self.handle)
  }
  {
    rows_affected: ffi_changes(self.handle).to_int64(),
    last_insert_id: ffi_last_id(self.handle),
  }
}

///|
pub impl @moondb.Driver for SqliteDriver with fn query(self, sql, params) {
  let st = self.prepare_bound(sql, params)
  let ncol = ffi_col_count(st)
  let cols = column_names(st)
  let rows : Array[@moondb.Row] = []
  let mut term = sqlite_done
  for ;; {
    let rc = ffi_step(st)
    if rc != sqlite_row {
      term = rc
      break
    }
    rows.push({ columns: cols, values: read_row(st, ncol), })
  }
  ffi_finalize(st) |> ignore
  // A mid-scan error must surface, not silently truncate the result the way a bare
  // `break` on any non-row code would.
  if term != sqlite_done {
    raise_sqlite(self.handle)
  }
  rows
}

///|
/// A streaming cursor over a live prepared statement: each `next` steps SQLite once and
/// materialises a single row.
struct SqliteCursor {
  driver : SqliteDriver
  st : Int64
  cols : Array[String]
  ncol : Int32
  mut done : Bool
}

///|
pub impl @moondb.Cursor for SqliteCursor with fn next(self : SqliteCursor) -> @moondb.Row? raise @moondb.DbError {
  if self.done {
    return None
  }
  let rc = ffi_step(self.st)
  if rc != sqlite_row {
    ffi_finalize(self.st) |> ignore
    self.done = true
    if rc != sqlite_done {
      raise_sqlite(self.driver.handle)
    }
    return None
  }
  Some({ columns: self.cols, values: read_row(self.st, self.ncol), })
}

///|
pub impl @moondb.Cursor for SqliteCursor with fn close(self : SqliteCursor) -> Unit {
  if !self.done {
    ffi_finalize(self.st) |> ignore
    self.done = true
  }
}

///|
pub impl @moondb.Driver for SqliteDriver with fn query_stream(self, sql, params) {
  let st = self.prepare_bound(sql, params)
  let ncol = ffi_col_count(st)
  let cols = column_names(st)
  SqliteCursor::{ driver: self, st, cols, ncol, done: false, }
}

///|
pub impl @moondb.Driver for SqliteDriver with fn begin(self) {
  self.run_txn("BEGIN")
}

///|
pub impl @moondb.Driver for SqliteDriver with fn begin_with(self, opts) {
  self.ensure_open()
  match opts.isolation {
    Some(@moondb.IsolationLevel::ReadUncommitted) =>
      self.run_txn("PRAGMA read_uncommitted = ON")
    Some(_) => self.run_txn("PRAGMA read_uncommitted = OFF")
    None => ()
  }
  match opts.access {
    @moondb.AccessMode::ReadOnly => {
      self.run_txn("PRAGMA query_only = ON")
      self.read_only_tx = true
    }
    @moondb.AccessMode::ReadWrite => self.read_only_tx = false
  }
  self.run_txn("BEGIN")
}

///|
pub impl @moondb.Driver for SqliteDriver with fn commit(self) {
  self.run_txn("COMMIT")
  if self.read_only_tx {
    self.read_only_tx = false
    self.run_txn("PRAGMA query_only = OFF")
  }
}

///|
pub impl @moondb.Driver for SqliteDriver with fn rollback(self) {
  self.run_txn("ROLLBACK")
  if self.read_only_tx {
    self.read_only_tx = false
    self.run_txn("PRAGMA query_only = OFF")
  }
}

///|
pub impl @moondb.Driver for SqliteDriver with fn close(self) {
  // Best-effort and idempotent: finalise cached statements and free the sqlite3*
  // exactly once, then mark closed so later statements raise Closed.
  if !self.closed {
    self.clear_stmt_cache()
    ffi_close(self.handle) |> ignore
    self.closed = true
  }
}

///|
pub impl @moondb.Driver for SqliteDriver with fn dialect(_self) {
  @moondb.Dialect::Sqlite
}

///|
pub impl @moondb.Driver for SqliteDriver with fn spec(_self) {
  @moondb.sqlite_spec
}

///|
pub impl @moondb.Driver for SqliteDriver with fn prepare(self, sql) {
  self.prepare_stmt(sql)
}

///|
pub extend SqliteDriver with @moondb.Driver::{
  execute,
  begin,
  begin_with,
  ping,
  close,
  query_stream,
  commit,
  query,
  rollback,
  dialect,
  spec,
  prepare,
  capabilities,
}

///|
pub extend SqliteCursor with @moondb.Cursor::{close, next}
