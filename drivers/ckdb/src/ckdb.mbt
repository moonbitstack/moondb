// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Which server is answering on the PostgreSQL wire. The two speak the same protocol
/// and the same dialect, so nothing below this line can tell them apart; a query layer
/// above it has to, because a server that accepts `LISTEN` and one that answers
/// `syntax error at or near "listen"` fail in different places.
#derive(Eq)
pub(all) enum Server {
  Postgres
  Cockroach
}

///|
pub fn Server::name(self : Server) -> String {
  match self {
    Postgres => "postgres"
    Cockroach => "cockroachdb"
  }
}

///|
/// The server a `SELECT version()` answer names. CockroachDB reports itself as
/// `CockroachDB CCL v24.3.0 (x86_64-…, built …)`, PostgreSQL as `PostgreSQL 16.4 …`,
/// and a compatibility layer that borrows the string is still that layer.
pub fn Server::from_version(version : String) -> Server {
  let lowered = version.to_lower()
  if lowered.contains("cockroach") {
    Cockroach
  } else {
    Postgres
  }
}

///|
/// Comparing two server names is the whole point of naming them.
pub extend Server with Eq::{not_equal, equal}

///|
/// Connect the way [`@moonpostgres.PgConn::connect`] does — the protocol is the same
/// one, and there is nothing to translate.
pub async fn connect(
  host : String,
  port : Int32,
  user : String,
  password : String,
  database : String,
  tls? : @tls.Client,
) -> @moonpostgres.PgConn raise @moondb.DbError {
  @moonpostgres.PgConn::connect(host, port, user, password, database, tls?)
}

///|
/// The server's own version sentence, as it answered.
pub async fn version(
  conn : &@moondb.AsyncDriver,
) -> String raise @moondb.DbError {
  let rows = conn.query("SELECT version() AS version", [])
  guard rows.length() > 0 else {
    raise @moondb.DbError::QueryError("SELECT version() returned no rows")
  }
  rows[0].text_by("version")
}

///|
/// Which server is behind this connection, asked rather than assumed.
pub async fn server_of(
  conn : &@moondb.AsyncDriver,
) -> Server raise @moondb.DbError {
  Server::from_version(version(conn))
}

///|
/// Open dialect capability descriptor for the detected server.
pub fn spec_for(server : Server) -> @moondb.DialectSpec {
  match server {
    Postgres => @moondb.postgres_spec
    Cockroach => @moondb.cockroach_spec
  }
}

///|
/// What *this server* can do, as opposed to what the driver implements.
/// [`@moondb.Capabilities::for_dialect`] describes the PostgreSQL implementation;
/// CockroachDB is not PostgreSQL, and the difference that matters to a caller is
/// `notifications`: `LISTEN` and `NOTIFY` do not exist there, so a query layer that
/// plans to wait for a notification has to poll instead.
///
/// The rest of the PostgreSQL surface does hold on CockroachDB — cursors, savepoints,
/// `COPY` in both directions, `RETURNING` — which is why this clears one flag and not
/// a row of them.
pub fn capabilities_for(server : Server) -> @moondb.Capabilities {
  let base = @moondb.Capabilities::for_dialect(@moondb.Dialect::Postgres)
  match server {
    Postgres => base
    Cockroach => { ..base, notifications: false, }
  }
}

///|
/// CockroachDB connection wrapper reporting `@moondb.cockroach_spec`,
/// CockroachDB server capabilities, and helpers for `cockroach_restart`
/// retryable transactions and `AS OF SYSTEM TIME` historical reads.
pub(all) struct CkdbConn {
  conn : @moonpostgres.PgConn
}

///|
pub fn CkdbConn::new(conn : @moonpostgres.PgConn) -> CkdbConn {
  { conn, }
}

///|
pub fn CkdbConn::inner(self : CkdbConn) -> @moonpostgres.PgConn {
  self.conn
}

///|
pub async fn CkdbConn::connect(
  host : String,
  port : Int32,
  user : String,
  password : String,
  database : String,
  tls? : @tls.Client,
) -> CkdbConn raise @moondb.DbError {
  CkdbConn::new(connect(host, port, user, password, database, tls?))
}

///|
pub async fn CkdbConn::version(self : CkdbConn) -> String raise @moondb.DbError {
  version(self)
}

///|
pub async fn CkdbConn::server(self : CkdbConn) -> Server raise @moondb.DbError {
  server_of(self)
}

///|
pub async fn CkdbConn::query_as_of(
  self : CkdbConn,
  sql : String,
  params : Array[@moondb.Value],
  system_time : String,
) -> Array[@moondb.Row] raise @moondb.DbError {
  query_as_of(self, sql, params, system_time)
}

///|
pub async fn[T] CkdbConn::retry_tx(
  self : CkdbConn,
  backoff~ : @moonward.Backoff = default_retry_backoff(),
  sleep? : async (Int32) -> Unit noraise,
  random? : (Int32) -> Double,
  body : async (&@moondb.AsyncDriver) -> T raise @moondb.DbError,
) -> T raise @moondb.DbError {
  run_retryable_tx(self, backoff~, sleep?, random?, body)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn execute(self, sql, params) {
  @moondb.AsyncDriver::execute(self.conn, sql, params)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn query(self, sql, params) {
  @moondb.AsyncDriver::query(self.conn, sql, params)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn query_stream(
  self,
  sql,
  params,
) {
  @moondb.AsyncDriver::query_stream(self.conn, sql, params)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn begin(self) {
  @moondb.AsyncDriver::begin(self.conn)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn begin_with(self, opts) {
  @moondb.AsyncDriver::begin_with(self.conn, opts)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn commit(self) {
  @moondb.AsyncDriver::commit(self.conn)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn rollback(self) {
  @moondb.AsyncDriver::rollback(self.conn)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn close(self) {
  @moondb.AsyncDriver::close(self.conn)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn ping(self) {
  @moondb.AsyncDriver::ping(self.conn)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn prepare(self, sql) {
  @moondb.AsyncDriver::prepare(self.conn, sql)
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn dialect(_self) {
  @moondb.Dialect::Postgres
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn spec(_self) {
  @moondb.cockroach_spec
}

///|
pub impl @moondb.AsyncDriver for CkdbConn with fn capabilities(_self) {
  capabilities_for(Server::Cockroach)
}

///|
pub extend CkdbConn with @moondb.AsyncDriver::{
  execute,
  query,
  query_stream,
  begin,
  begin_with,
  commit,
  rollback,
  close,
  ping,
  prepare,
  dialect,
  spec,
  capabilities,
}

///|
/// Validate a CockroachDB `AS OF SYSTEM TIME` expression before placing it
/// in SQL text, rejecting statement terminators and comment markers.
pub fn validate_system_time(expr : String) -> String raise @moondb.DbError {
  let trimmed = expr.trim().to_owned()
  if trimmed.is_empty() {
    raise @moondb.DbError::QueryError("AS OF SYSTEM TIME expression is empty")
  }
  if trimmed.contains(";") ||
    trimmed.contains("\n") ||
    trimmed.contains("\r") ||
    trimmed.contains("--") ||
    trimmed.contains("/*") ||
    trimmed.contains("*/") {
    raise @moondb.DbError::QueryError(
      "AS OF SYSTEM TIME expression contains disallowed SQL token",
    )
  }
  trimmed
}

///|
/// Append `AS OF SYSTEM TIME <expr>` to a `SELECT` statement, placing it
/// before any trailing semicolon.
pub fn as_of_system_time_sql(
  sql : String,
  system_time : String,
) -> String raise @moondb.DbError {
  let expr = validate_system_time(system_time)
  let trimmed = sql.trim_end().to_owned()
  if trimmed.has_suffix(";") {
    let base = trimmed[0:trimmed.length() - 1].to_owned().trim_end().to_owned()
    base + " AS OF SYSTEM TIME " + expr + ";"
  } else {
    trimmed + " AS OF SYSTEM TIME " + expr
  }
}

///|
async fn rollback_quiet(conn : &@moondb.AsyncDriver) -> Unit noraise {
  conn.rollback() catch {
    _ => ()
  }
}

///|
/// Execute a read-only historical snapshot query at `AS OF SYSTEM TIME <expr>`
/// inside a transaction so the snapshot timestamp applies uniformly to complex
/// queries (including `WHERE`, `ORDER BY`, `LIMIT`, and CTEs).
pub async fn query_as_of(
  conn : &@moondb.AsyncDriver,
  sql : String,
  params : Array[@moondb.Value],
  system_time : String,
) -> Array[@moondb.Row] raise @moondb.DbError {
  let expr = validate_system_time(system_time)
  conn.begin()
  errdefer (@async.protect_from_cancel(async fn() { rollback_quiet(conn) }) catch {
    _ => ()
  })
  conn.execute("SET TRANSACTION AS OF SYSTEM TIME " + expr, []) |> ignore
  let result = conn.query(sql, params)
  conn.commit()
  result
}
