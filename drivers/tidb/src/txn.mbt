// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// TiDB transaction locking mode. Pessimistic transactions acquire locks as
/// statements execute (MySQL-like); optimistic transactions buffer writes and
/// validate conflicts at commit time.
#derive(Eq)
pub(all) enum TxnMode {
  Pessimistic
  Optimistic
}

///|
pub extend TxnMode with Eq::{not_equal, equal}

///|
pub fn TxnMode::sql_name(self : TxnMode) -> String {
  match self {
    Pessimistic => "pessimistic"
    Optimistic => "optimistic"
  }
}

///|
pub fn TxnMode::begin_sql(self : TxnMode) -> String {
  match self {
    Pessimistic => "BEGIN PESSIMISTIC"
    Optimistic => "BEGIN OPTIMISTIC"
  }
}

///|
pub fn TxnMode::set_sql(self : TxnMode) -> String {
  "SET @@tidb_txn_mode = '" + self.sql_name() + "'"
}

///|
pub fn TxnMode::parse(raw : String) -> TxnMode? {
  match raw.trim().to_lower() {
    "pessimistic" => Some(Pessimistic)
    "optimistic" => Some(Optimistic)
    _ => None
  }
}

///|
/// Build the SQL statements to start a transaction on TiDB according to
/// `options` and the connection's transaction locking mode.
pub fn tidb_tx_statements(
  options : @moondb.TxOptions,
  mode~ : TxnMode = Pessimistic,
) -> Array[String] {
  let stmts : Array[String] = []
  match options.isolation {
    None => ()
    Some(iso) =>
      match iso {
        @moondb.IsolationLevel::ReadUncommitted =>
          stmts.push("SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED")
        @moondb.IsolationLevel::ReadCommitted =>
          stmts.push("SET TRANSACTION ISOLATION LEVEL READ COMMITTED")
        @moondb.IsolationLevel::RepeatableRead
        | @moondb.IsolationLevel::Snapshot =>
          stmts.push("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        @moondb.IsolationLevel::Serializable =>
          stmts.push("SET TRANSACTION ISOLATION LEVEL SERIALIZABLE")
      }
  }
  match options.access {
    @moondb.AccessMode::ReadOnly => stmts.push("START TRANSACTION READ ONLY")
    @moondb.AccessMode::ReadWrite => stmts.push(mode.begin_sql())
  }
  stmts
}

///|
/// Validate a TiDB `AS OF TIMESTAMP` / `@@tidb_snapshot` timestamp literal so
/// it cannot break out of single quotes or inject extra statements.
pub fn validate_as_of_timestamp(
  timestamp : String,
) -> String raise @moondb.DbError {
  let trimmed = timestamp.trim().to_owned()
  if trimmed.is_empty() {
    raise @moondb.DbError::QueryError("AS OF TIMESTAMP must not be empty")
  }
  if trimmed.contains("'") ||
    trimmed.contains(";") ||
    trimmed.contains("--") ||
    trimmed.contains("/*") ||
    trimmed.contains("*/") ||
    trimmed.contains("\\") {
    raise @moondb.DbError::QueryError(
      "AS OF TIMESTAMP contains disallowed SQL characters",
    )
  }
  trimmed
}

///|
/// SQL statement to pin the session to a historical MVCC snapshot.
pub fn as_of_snapshot_sql(timestamp : String) -> String raise @moondb.DbError {
  let safe = validate_as_of_timestamp(timestamp)
  "SET @@tidb_snapshot = '" + safe + "'"
}

///|
/// SQL statement to clear the session snapshot back to the latest read view.
pub fn clear_snapshot_sql() -> String {
  "SET @@tidb_snapshot = ''"
}

///|
/// Build a lock-free historical snapshot query using TiDB's `AS OF TIMESTAMP`
/// clause with backtick-quoted identifiers.
pub fn as_of_select_sql(
  table : String,
  timestamp : String,
  columns~ : Array[String] = [],
  where_clause~ : String = "",
) -> String raise @moondb.DbError {
  let tbl = table.trim().to_owned()
  if tbl.is_empty() {
    raise @moondb.DbError::QueryError("table name must not be empty")
  }
  let safe_ts = validate_as_of_timestamp(timestamp)
  let cols_sql = if columns.is_empty() {
    "*"
  } else {
    let quoted : Array[String] = []
    for col in columns {
      let trimmed = col.trim().to_owned()
      if trimmed.is_empty() {
        raise @moondb.DbError::QueryError("column name must not be empty")
      }
      quoted.push(@moondb.tidb_spec.quote_ident(trimmed))
    }
    quoted.join(", ")
  }
  let base = "SELECT " +
    cols_sql +
    " FROM " +
    @moondb.tidb_spec.quote_ident(tbl) +
    " AS OF TIMESTAMP '" +
    safe_ts +
    "'"
  let wh = where_clause.trim().to_owned()
  if wh.is_empty() {
    base
  } else {
    base + " WHERE " + wh
  }
}
