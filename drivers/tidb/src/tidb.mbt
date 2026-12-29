// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// TiDB's open dialect descriptor from `moondb`.
pub let tidb_spec : @moondb.DialectSpec = @moondb.tidb_spec

///|
/// Which server is answering on the MySQL wire. TiDB reports a MySQL version
/// *and* its own in the same string (`8.0.11-TiDB-v8.5.0-…`), so the sentence
/// has to be read rather than assumed: a statement that works on MySQL 8 may
/// not parse here, and one that works on TiDB may not exist there.
#derive(Eq)
pub(all) enum Server {
  Mysql
  Mariadb
  Tidb
}

///|
pub fn Server::name(self : Server) -> String {
  match self {
    Mysql => "mysql"
    Mariadb => "mariadb"
    Tidb => "tidb"
  }
}

///|
/// The server a `SELECT VERSION()` answer names. The order matters: TiDB
/// prefixes its answer with a MySQL version for the benefit of old clients, so
/// `tidb` has to be looked for before the string is taken at face value.
pub fn Server::from_version(version : String) -> Server {
  let lowered = version.to_lower()
  if lowered.contains("tidb") {
    Tidb
  } else if lowered.contains("mariadb") {
    Mariadb
  } else {
    Mysql
  }
}

///|
/// Connect the way [`@client.MysqlConn::connect`] does — the protocol is the
/// same one.
pub async fn connect(
  host : String,
  port : Int32,
  user : String,
  password : String,
  database : String,
  tls? : @tls.Client,
) -> @client.MysqlConn {
  @client.MysqlConn::connect(host, port, user, password, database, tls?)
}

///|
/// The server's own version sentence, as it answered.
pub async fn version(conn : @client.MysqlConn) -> String raise @moondb.DbError {
  let rows = conn.query("SELECT VERSION() AS version", []) catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
  guard rows.length() > 0 else {
    raise @moondb.DbError::QueryError("SELECT VERSION() returned no rows")
  }
  rows[0].text_by("version")
}

///|
/// Which server is behind this connection, asked rather than assumed.
pub async fn server_of(
  conn : @client.MysqlConn,
) -> Server raise @moondb.DbError {
  Server::from_version(version(conn))
}

///|
/// What *this server* can do, as opposed to what the driver implements. On TiDB
/// the one flag that has to go is `multiple_result_sets`: a stored procedure
/// that returns a result set is rejected at `CREATE PROCEDURE` time, so
/// `query_multi` has nothing to read. Everything else the MySQL driver offers
/// — prepared statements, savepoints, transactions, unsigned 64-bit columns —
/// holds.
pub fn capabilities_for(server : Server) -> @moondb.Capabilities {
  let base = @moondb.Capabilities::for_dialect(@moondb.Dialect::Mysql)
  match server {
    Mysql | Mariadb => base
    Tidb => { ..base, multiple_result_sets: false, }
  }
}

///|
/// Comparing two server names is the whole point of naming them.
pub extend Server with Eq::{not_equal, equal}

///|
/// TiDB connection wrapper implementing `@moondb.AsyncDriver` with TiDB's open
/// `DialectSpec`, transaction locking mode control, `AS OF TIMESTAMP` snapshot
/// reads, vector parameter normalization, and batched `AsyncBulkIngest`.
pub struct TidbConn {
  inner : @client.MysqlConn
  server : Server
  mut tx_mode : TxnMode
}

///|
/// Wrap an already-open `@client.MysqlConn` as a `TidbConn`.
pub fn TidbConn::wrap(
  conn : @client.MysqlConn,
  server~ : Server = Tidb,
  tx_mode~ : TxnMode = Pessimistic,
) -> TidbConn {
  { inner: conn, server, tx_mode, }
}

///|
/// Connect to a TiDB server, detect its server identity via `SELECT VERSION()`,
/// and return a `TidbConn`.
pub async fn TidbConn::connect(
  host : String,
  port : Int32,
  user : String,
  password : String,
  database : String,
  tls? : @tls.Client,
  tx_mode~ : TxnMode = Pessimistic,
) -> TidbConn raise @moondb.DbError {
  let conn = connect(host, port, user, password, database, tls?) catch {
    e => raise @moondb.DbError::ConnectError(e.to_string())
  }
  let detected = server_of(conn)
  { inner: conn, server: detected, tx_mode, }
}

///|
pub fn TidbConn::raw(self : TidbConn) -> @client.MysqlConn {
  self.inner
}

///|
pub fn TidbConn::server(self : TidbConn) -> Server {
  self.server
}

///|
pub fn TidbConn::txn_mode(self : TidbConn) -> TxnMode {
  self.tx_mode
}

///|
/// Explicitly switch the session transaction locking mode between
/// `Pessimistic` and `Optimistic`.
pub async fn TidbConn::set_txn_mode(
  self : TidbConn,
  mode : TxnMode,
) -> Unit raise @moondb.DbError {
  let _ = self.inner.execute(mode.set_sql(), []) catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
  self.tx_mode = mode
}

///|
fn normalize_params(params : Array[@moondb.Value]) -> Array[@moondb.Value] {
  params.map(normalize_param)
}

///|
/// Execute a lock-free historical snapshot query pinned to `timestamp`,
/// always restoring `@@tidb_snapshot` afterwards even on query failure.
pub async fn TidbConn::as_of_query(
  self : TidbConn,
  timestamp : String,
  sql : String,
  params : Array[@moondb.Value],
) -> Array[@moondb.Row] raise @moondb.DbError {
  let pin = as_of_snapshot_sql(timestamp)
  let _ = self.inner.execute(pin, []) catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
  let result : Result[Array[@moondb.Row], @moondb.DbError] = try {
    let rows = self.inner.query(sql, normalize_params(params)) catch {
      e => raise @moondb.DbError::QueryError(e.to_string())
    }
    Ok(rows)
  } catch {
    e => Err(e)
  }
  try {
    let _ = self.inner.execute(clear_snapshot_sql(), [])
  } catch {
    _ => ()
  }
  match result {
    Ok(rows) => rows
    Err(e) => raise e
  }
}

///|
/// Create a batched multi-row `INSERT` ingest handle for `table`.
pub fn TidbConn::bulk_ingest(
  self : TidbConn,
  table : String,
  columns : Array[String],
  batch_size~ : Int32 = 500,
) -> TidbBulkIngest raise @moondb.DbError {
  TidbBulkIngest::new(self, table, columns, batch_size~)
}

///|
pub async fn TidbConn::execute(
  self : TidbConn,
  sql : String,
  params : Array[@moondb.Value],
) -> @moondb.ExecResult raise @moondb.DbError {
  self.inner.execute(sql, normalize_params(params)) catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
}

///|
pub async fn TidbConn::query(
  self : TidbConn,
  sql : String,
  params : Array[@moondb.Value],
) -> Array[@moondb.Row] raise @moondb.DbError {
  self.inner.query(sql, normalize_params(params)) catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
}

///|
pub async fn TidbConn::query_stream(
  self : TidbConn,
  sql : String,
  params : Array[@moondb.Value],
) -> &@moondb.AsyncCursor raise @moondb.DbError {
  let stream = self.inner.query_stream(sql, normalize_params(params)) catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
  stream
}

///|
pub async fn TidbConn::begin(self : TidbConn) -> Unit raise @moondb.DbError {
  let _ = self.inner.execute(self.tx_mode.begin_sql(), []) catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
}

///|
pub async fn TidbConn::begin_with(
  self : TidbConn,
  options : @moondb.TxOptions,
) -> Unit raise @moondb.DbError {
  for stmt in tidb_tx_statements(options, mode=self.tx_mode) {
    let _ = self.inner.execute(stmt, []) catch {
      e => raise @moondb.DbError::QueryError(e.to_string())
    }
  }
}

///|
pub async fn TidbConn::commit(self : TidbConn) -> Unit raise @moondb.DbError {
  self.inner.commit() catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
}

///|
pub async fn TidbConn::rollback(self : TidbConn) -> Unit raise @moondb.DbError {
  self.inner.rollback() catch {
    e => raise @moondb.DbError::QueryError(e.to_string())
  }
}

///|
pub fn TidbConn::close(self : TidbConn) -> Unit {
  self.inner.close()
}

///|
pub async fn TidbConn::ping(self : TidbConn) -> Bool {
  self.inner.ping()
}

///|
pub async fn TidbConn::prepare(
  self : TidbConn,
  sql : String,
) -> &@moondb.AsyncStmt raise @moondb.DbError {
  self.inner.prepare(sql)
}

///|
pub fn TidbConn::dialect(self : TidbConn) -> @moondb.Dialect {
  ignore(self)
  @moondb.Dialect::Mysql
}

///|
pub fn TidbConn::spec(self : TidbConn) -> @moondb.DialectSpec {
  ignore(self)
  @moondb.tidb_spec
}

///|
pub fn TidbConn::capabilities(self : TidbConn) -> @moondb.Capabilities {
  capabilities_for(self.server)
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn execute(self, sql, params) {
  self.execute(sql, params)
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn query(self, sql, params) {
  self.query(sql, params)
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn query_stream(
  self,
  sql,
  params,
) {
  self.query_stream(sql, params)
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn begin(self) {
  self.begin()
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn begin_with(self, options) {
  self.begin_with(options)
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn commit(self) {
  self.commit()
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn rollback(self) {
  self.rollback()
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn close(self) {
  self.close()
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn ping(self) {
  self.ping()
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn prepare(self, sql) {
  self.prepare(sql)
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn dialect(self) {
  self.dialect()
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn spec(self) {
  self.spec()
}

///|
pub impl @moondb.AsyncDriver for TidbConn with fn capabilities(self) {
  self.capabilities()
}
