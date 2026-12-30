// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Embedded ClickHouse (chDB) adapter contract.
//
// `ChdbSession` defines the minimal injectable session boundary so native
// C-FFI bindings, Wasm engines, and pure in-memory test doubles all plug into
// `ChdbConn` cleanly across every target without mandatory linker dependencies.

///|
/// Output format requested from an embedded chDB session.
#derive(Eq, Debug)
pub(all) enum ChdbFormat {
  RowBinaryWithNamesAndTypes
  RowBinary
  JsonEachRow
  Csv
  Native
  Custom(String)
}

///|
/// Render the ClickHouse format name string.
pub fn ChdbFormat::to_string(self : ChdbFormat) -> String {
  match self {
    ChdbFormat::RowBinaryWithNamesAndTypes => "RowBinaryWithNamesAndTypes"
    ChdbFormat::RowBinary => "RowBinary"
    ChdbFormat::JsonEachRow => "JSONEachRow"
    ChdbFormat::Csv => "CSV"
    ChdbFormat::Native => "Native"
    ChdbFormat::Custom(name) => name
  }
}

///|
/// Configuration for opening or wrapping an embedded chDB session.
pub struct ChdbConfig {
  /// Optional on-disk storage directory; `None` runs fully in-memory.
  path : String?
  /// Default logical database name.
  database : String
  /// Default wire format for raw queries.
  format : ChdbFormat
  /// Session-level ClickHouse settings forwarded on every query.
  settings : Array[(String, String)]
}

///|
/// Build a configuration targeting an on-disk or in-memory chDB directory.
pub fn ChdbConfig::new(
  path? : String,
  database~ : String = "default",
  format~ : ChdbFormat = ChdbFormat::RowBinaryWithNamesAndTypes,
  settings~ : Array[(String, String)] = [],
) -> ChdbConfig {
  { path, database, format, settings: settings.copy(), }
}

///|
/// Build an in-memory chDB configuration.
pub fn ChdbConfig::memory(
  database~ : String = "default",
  settings~ : Array[(String, String)] = [],
) -> ChdbConfig {
  ChdbConfig::new(database~, settings~)
}

///|
/// Result payload returned by a single [`ChdbSession::query_raw`] invocation.
pub struct ChdbResponse {
  /// Raw encoded bytes in the requested output format.
  bytes : Bytes
  /// Rows read reported by the engine.
  rows_read : Int64
  /// Rows written reported by the engine.
  rows_written : Int64
  /// Bytes read reported by the engine.
  bytes_read : Int64
  /// Elapsed query time in seconds.
  elapsed_secs : Double
  /// Optional engine error string (`Code: N. DB::Exception: ...`).
  error : String?
}

///|
/// Build a successful [`ChdbResponse`].
pub fn ChdbResponse::ok(
  bytes : Bytes,
  rows_read~ : Int64 = 0L,
  rows_written~ : Int64 = 0L,
  bytes_read~ : Int64 = 0L,
  elapsed_secs~ : Double = 0.0,
) -> ChdbResponse {
  { bytes, rows_read, rows_written, bytes_read, elapsed_secs, error: None, }
}

///|
/// Build a failed [`ChdbResponse`] carrying an engine exception message.
pub fn ChdbResponse::err(message : String) -> ChdbResponse {
  {
    bytes: b"",
    rows_read: 0L,
    rows_written: 0L,
    bytes_read: 0L,
    elapsed_secs: 0.0,
    error: Some(message),
  }
}

///|
/// Open session contract for embedded ClickHouse (chDB) backends.
///
/// Implement this trait on a C-FFI handle wrapping `libchdb` (native target),
/// a Wasm/JS worker adapter, or a pure test double.
pub(open) trait ChdbSession {
  /// Execute `sql` returning results encoded in `format`.
  /// Bound parameters are passed separately as `(name, raw_utf8_bytes)` pairs.
  fn query_raw(Self, String, String, Array[(String, Bytes)]) -> ChdbResponse raise @moondb.DbError
  /// Release any underlying session resources.
  fn close(Self) -> Unit
}

///|
/// Map a chDB engine error string onto a classified [`@moondb.DbError`].
fn chdb_error_of(message : String) -> @moondb.DbError {
  let code = if message.has_prefix("Code: ") {
    let rest = message[6:].to_owned()
    match rest.find(".") {
      Some(at) => parse_code(rest[:at].trim().to_owned())
      None => None
    }
  } else {
    None
  }
  let kind = match code {
    Some(n) => kind_of(n)
    None => @moondb.ErrorKind::Database
  }
  let cleaned = exception_message(message)
  @moondb.DbError::Server({
    kind,
    sqlstate: None,
    code,
    message: if cleaned == "" {
      message
    } else {
      cleaned
    },
    detail: None,
    hint: None,
    severity: None,
  })
}

///|
/// Embedded ClickHouse connection backed by any [`ChdbSession`].
pub struct ChdbConn {
  config : ChdbConfig
  session : &ChdbSession
  mut query_id : String?
  settings : Array[(String, String)]
  mut closed : Bool
  mut in_transaction : Bool
}

///|
/// Wrap an injectable [`ChdbSession`] as a [`ChdbConn`].
pub fn ChdbConn::new(
  session : &ChdbSession,
  config~ : ChdbConfig = ChdbConfig::memory(),
  query_id? : String,
) -> ChdbConn {
  {
    config,
    session,
    query_id,
    settings: config.settings.copy(),
    closed: false,
    in_transaction: false,
  }
}

///|
fn ChdbConn::ensure_open(self : ChdbConn) -> Unit raise @moondb.DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
}

///|
/// Run a raw query against the underlying session using `format`.
pub fn ChdbConn::query_raw(
  self : ChdbConn,
  sql : String,
  format? : ChdbFormat,
) -> ChdbResponse raise @moondb.DbError {
  self.ensure_open()
  let fmt = match format {
    Some(f) => f
    None => self.config.format
  }
  let resp = self.session.query_raw(sql, fmt.to_string(), [])
  match resp.error {
    Some(msg) => raise chdb_error_of(msg)
    None => resp
  }
}

///|
/// Run a non-row statement and return reported rows written.
pub fn ChdbConn::execute(
  self : ChdbConn,
  sql : String,
  params : Array[@moondb.Value],
) -> @moondb.ExecResult raise @moondb.DbError {
  self.ensure_open()
  let bound = bind(sql, params)
  let resp = self.session.query_raw(bound.sql, "Null", bound.params)
  match resp.error {
    Some(msg) => raise chdb_error_of(msg)
    None => { rows_affected: resp.rows_written, last_insert_id: 0L, }
  }
}

///|
/// Run a row-returning statement and decode `RowBinaryWithNamesAndTypes`.
pub fn ChdbConn::query(
  self : ChdbConn,
  sql : String,
  params : Array[@moondb.Value],
) -> Array[@moondb.Row] raise @moondb.DbError {
  self.ensure_open()
  let bound = bind(sql, params)
  let resp = self.session.query_raw(
    bound.sql,
    "RowBinaryWithNamesAndTypes",
    bound.params,
  )
  match resp.error {
    Some(msg) => raise chdb_error_of(msg)
    None => decode_table(resp.bytes)
  }
}

///|
pub fn ChdbConn::set_query_id(self : ChdbConn, id : String?) -> Unit {
  self.query_id = id
}

///|
pub fn ChdbConn::query_id(self : ChdbConn) -> String? {
  self.query_id
}

///|
pub fn ChdbConn::set_setting(
  self : ChdbConn,
  key : String,
  value : String,
) -> Unit {
  for i in 0..<self.settings.length() {
    if self.settings[i].0 == key {
      self.settings[i] = (key, value)
      return
    }
  }
  self.settings.push((key, value))
}

///|
pub fn ChdbConn::clear_settings(self : ChdbConn) -> Unit {
  self.settings.clear()
}

///|
pub fn ChdbConn::settings(self : ChdbConn) -> Array[(String, String)] {
  self.settings.copy()
}

///|
pub fn ChdbConn::database(self : ChdbConn) -> String {
  self.config.database
}

///|
pub fn ChdbConn::begin(self : ChdbConn) -> Unit raise @moondb.DbError {
  self.ensure_open()
  self.in_transaction = true
}

///|
pub fn ChdbConn::commit(self : ChdbConn) -> Unit raise @moondb.DbError {
  self.ensure_open()
  self.in_transaction = false
}

///|
pub fn ChdbConn::rollback(self : ChdbConn) -> Unit raise @moondb.DbError {
  self.ensure_open()
  self.in_transaction = false
}

///|
pub fn ChdbConn::in_transaction(self : ChdbConn) -> Bool {
  self.in_transaction
}

///|
pub fn ChdbConn::close(self : ChdbConn) -> Unit {
  if !self.closed {
    self.closed = true
    self.session.close()
  }
}

///|
pub fn ChdbConn::ping(self : ChdbConn) -> Bool {
  if self.closed {
    return false
  }
  try {
    self.query("SELECT 1", []) |> ignore
    true
  } catch {
    _ => false
  }
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn dialect(_self) {
  @moondb.Dialect::Clickhouse
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn spec(_self) {
  @moondb.clickhouse_spec
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn execute(self, sql, params) {
  ChdbConn::execute(self, sql, params)
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn query(self, sql, params) {
  ChdbConn::query(self, sql, params)
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn begin(self) -> Unit raise @moondb.DbError {
  ChdbConn::begin(self)
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn commit(self) -> Unit raise @moondb.DbError {
  ChdbConn::commit(self)
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn rollback(self) -> Unit raise @moondb.DbError {
  ChdbConn::rollback(self)
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn close(self) -> Unit {
  ChdbConn::close(self)
}

///|
pub impl @moondb.AsyncDriver for ChdbConn with fn ping(self) -> Bool {
  ChdbConn::ping(self)
}

///|
pub extend ChdbConn with @moondb.AsyncDriver::{
  dialect,
  spec,
  query_stream,
  prepare,
  capabilities,
}
