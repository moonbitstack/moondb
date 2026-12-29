// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The parameters needed to reach a PostgreSQL backend — a connection descriptor,
/// not a connection. [`connect`](PgDriver::connect) opens the live [`PgConn`].
pub struct PgDriver {
  host : String
  port : Int32
  user : String
  password : String
  database : String
}

///|
/// Build a connection descriptor.
pub fn PgDriver::new(
  host~ : String,
  port~ : Int32 = 5432,
  user~ : String,
  password~ : String = "",
  database~ : String,
) -> PgDriver {
  { host, port, user, password, database, }
}

///|
/// Open the connection this descriptor points at.
pub async fn PgDriver::connect(self : PgDriver) -> PgConn raise DbError {
  PgConn::connect(self.host, self.port, self.user, self.password, self.database)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn execute(
  self : PgConn,
  sql : String,
  params : Array[Value],
) -> ExecResult raise DbError {
  PgConn::execute(self, sql, params)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn query(
  self : PgConn,
  sql : String,
  params : Array[Value],
) -> Array[Row] raise DbError {
  PgConn::query(self, sql, params)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn query_stream(
  self : PgConn,
  sql : String,
  params : Array[Value],
) -> &@moondb.AsyncCursor raise DbError {
  PgConn::query_stream(self, sql, params)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn begin(self : PgConn) -> Unit raise DbError {
  PgConn::begin(self)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn begin_with(
  self : PgConn,
  opts : @moondb.TxOptions,
) -> Unit raise DbError {
  PgConn::begin_with(self, opts)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn commit(self : PgConn) -> Unit raise DbError {
  PgConn::commit(self)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn rollback(self : PgConn) -> Unit raise DbError {
  PgConn::rollback(self)
}

///|
pub impl @moondb.AsyncDriver for PgConn with fn close(self : PgConn) -> Unit {
  PgConn::close(self)
}

///|
pub impl @moondb.AsyncCursor for PgRowStream with fn next(self : PgRowStream) -> Row? raise DbError {
  PgRowStream::next(self)
}

///|
pub impl @moondb.AsyncCursor for PgRowStream with fn close(self : PgRowStream) -> Unit {
  PgRowStream::close(self) catch {
    _ => ()
  }
}

///|
/// This connection speaks PostgreSQL.
pub impl @moondb.AsyncDriver for PgConn with fn dialect(_self) {
  @moondb.Dialect::Postgres
}

///|
/// Open dialect capability descriptor for PostgreSQL.
pub impl @moondb.AsyncDriver for PgConn with fn spec(_self) {
  @moondb.postgres_spec
}

///|
/// Prepare the statement on this connection, reusing the bounded LRU cache.
pub impl @moondb.AsyncDriver for PgConn with fn prepare(self, sql) {
  self.prepare_stmt(sql)
}

///|
pub extend PgConn with @moondb.AsyncDriver::{
  dialect,
  spec,
  capabilities,
  prepare,
}
