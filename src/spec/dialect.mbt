// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Built-in SQL dialects. Third-party databases should construct an open
/// `DialectSpec` via `DialectSpec::custom` without modifying this enum.
#derive(Eq, @debug.Debug)
pub(all) enum Dialect {
  Sqlite
  Postgres
  Mysql
  Clickhouse
  Duckdb
  Sqlserver
}

///|
pub fn Dialect::placeholder(self : Dialect, n : Int32) -> String {
  match self {
    Postgres => "$" + n.to_string()
    Sqlserver => "@p" + n.to_string()
    Sqlite | Mysql | Clickhouse | Duckdb => "?"
  }
}

///|
pub fn Dialect::name(self : Dialect) -> String {
  match self {
    Sqlite => "sqlite"
    Postgres => "postgres"
    Mysql => "mysql"
    Clickhouse => "clickhouse"
    Duckdb => "duckdb"
    Sqlserver => "sqlserver"
  }
}

///|
pub fn Dialect::parse(name : String) -> Dialect? {
  match name.to_lower() {
    "sqlite" | "sqlite3" => Some(Sqlite)
    "postgres" | "postgresql" | "pg" => Some(Postgres)
    "mysql" | "mariadb" => Some(Mysql)
    "clickhouse" | "ch" => Some(Clickhouse)
    "duckdb" => Some(Duckdb)
    "sqlserver" | "mssql" | "tds" => Some(Sqlserver)
    _ => None
  }
}

///|
pub extend Dialect with Eq::{not_equal, equal}

///|
pub extend Dialect with Debug::{to_repr}

///|
/// Parameter placeholder syntax used by a SQL dialect.
#derive(Eq, @debug.Debug)
pub(all) enum PlaceholderStyle {
  Question
  Dollar
  AtP
  Colon
  Custom(String)
}

///|
pub extend PlaceholderStyle with Eq::{not_equal, equal}

///|
pub extend PlaceholderStyle with Debug::{to_repr}

///|
/// Open dialect capability descriptor allowing out-of-tree database drivers
/// to describe placeholder syntax, identifier quoting, savepoint SQL templates,
/// and SQL capabilities without modifying `moondb`'s closed `Dialect` enum.
#derive(Eq, @debug.Debug)
pub(all) struct DialectSpec {
  name : String
  placeholder_style : PlaceholderStyle
  ident_quote_open : String
  ident_quote_close : String
  supports_returning : Bool
  supports_upsert : Bool
  supports_transactions : Bool
  supports_savepoints : Bool
  supports_vector : Bool
  supports_pipeline : Bool
  supports_window : Bool
  backslash_escapes : Bool
  nested_block_comments : Bool
  hash_line_comments : Bool
  dollar_quotes : Bool
  savepoint_begin : String
  savepoint_release : String
  savepoint_rollback : String
}

///|
pub fn DialectSpec::custom(
  name : String,
  placeholder_style~ : PlaceholderStyle = Question,
  ident_quote_open~ : String = "\"",
  ident_quote_close~ : String = "\"",
  supports_returning~ : Bool = true,
  supports_upsert~ : Bool = true,
  supports_transactions~ : Bool = true,
  supports_savepoints~ : Bool = true,
  supports_vector~ : Bool = false,
  supports_pipeline~ : Bool = false,
  supports_window~ : Bool = true,
  backslash_escapes~ : Bool = false,
  nested_block_comments~ : Bool = false,
  hash_line_comments~ : Bool = false,
  dollar_quotes~ : Bool = false,
  savepoint_begin~ : String = "SAVEPOINT ",
  savepoint_release~ : String = "RELEASE SAVEPOINT ",
  savepoint_rollback~ : String = "ROLLBACK TO SAVEPOINT ",
) -> DialectSpec {
  {
    name,
    placeholder_style,
    ident_quote_open,
    ident_quote_close,
    supports_returning,
    supports_upsert,
    supports_transactions,
    supports_savepoints,
    supports_vector,
    supports_pipeline,
    supports_window,
    backslash_escapes,
    nested_block_comments,
    hash_line_comments,
    dollar_quotes,
    savepoint_begin,
    savepoint_release,
    savepoint_rollback,
  }
}

///|
pub fn DialectSpec::placeholder(self : DialectSpec, n : Int32) -> String {
  match self.placeholder_style {
    Question => "?"
    Dollar => "$" + n.to_string()
    AtP => "@p" + n.to_string()
    Colon => ":" + n.to_string()
    Custom(prefix) => prefix + n.to_string()
  }
}

///|
/// Whether this dialect reuses a single numbered placeholder for repeated `:name`.
pub fn DialectSpec::reuses_placeholder(self : DialectSpec) -> Bool {
  match self.placeholder_style {
    Dollar | AtP | Custom(_) => true
    Question | Colon => false
  }
}

///|
pub fn DialectSpec::quote_ident(self : DialectSpec, ident : String) -> String {
  let escaped = if self.ident_quote_close.is_empty() {
    ident
  } else {
    ident.replace_all(
      old=self.ident_quote_close,
      new=self.ident_quote_close + self.ident_quote_close,
    )
  }
  self.ident_quote_open + escaped + self.ident_quote_close
}

///|
pub let sqlite_spec : DialectSpec = DialectSpec::custom(
  "sqlite",
  supports_vector=true,
)

///|
pub let postgres_spec : DialectSpec = DialectSpec::custom(
  "postgres",
  placeholder_style=Dollar,
  supports_vector=true,
  supports_pipeline=true,
  nested_block_comments=true,
  dollar_quotes=true,
)

///|
pub let cockroach_spec : DialectSpec = DialectSpec::custom(
  "cockroachdb",
  placeholder_style=Dollar,
  supports_vector=true,
  nested_block_comments=true,
  dollar_quotes=true,
)

///|
pub let mysql_spec : DialectSpec = DialectSpec::custom(
  "mysql",
  ident_quote_open="`",
  ident_quote_close="`",
  supports_returning=false,
  supports_vector=true,
  backslash_escapes=true,
  hash_line_comments=true,
)

///|
pub let tidb_spec : DialectSpec = DialectSpec::custom(
  "tidb",
  ident_quote_open="`",
  ident_quote_close="`",
  supports_returning=false,
  supports_vector=true,
  backslash_escapes=true,
  hash_line_comments=true,
)

///|
pub let clickhouse_spec : DialectSpec = DialectSpec::custom(
  "clickhouse",
  ident_quote_open="`",
  ident_quote_close="`",
  supports_returning=false,
  supports_upsert=false,
  supports_transactions=false,
  supports_savepoints=false,
  supports_vector=true,
)

///|
pub let duckdb_spec : DialectSpec = DialectSpec::custom(
  "duckdb",
  supports_savepoints=false,
  supports_vector=true,
)

///|
pub let sqlserver_spec : DialectSpec = DialectSpec::custom(
  "sqlserver",
  placeholder_style=AtP,
  ident_quote_open="[",
  ident_quote_close="]",
  supports_returning=false,
  supports_upsert=false,
  supports_vector=true,
  savepoint_begin="SAVE TRANSACTION ",
  savepoint_release="",
  savepoint_rollback="ROLLBACK TRANSACTION ",
)

///|
pub fn Dialect::spec(self : Dialect) -> DialectSpec {
  match self {
    Sqlite => sqlite_spec
    Postgres => postgres_spec
    Mysql => mysql_spec
    Clickhouse => clickhouse_spec
    Duckdb => duckdb_spec
    Sqlserver => sqlserver_spec
  }
}

///|
pub fn DialectSpec::by_name(name : String) -> DialectSpec? {
  match name.to_lower() {
    "cockroach" | "cockroachdb" | "crdb" => Some(cockroach_spec)
    "tidb" => Some(tidb_spec)
    _ => Dialect::parse(name).map(d => d.spec())
  }
}

///|
pub extend DialectSpec with Eq::{not_equal, equal}

///|
pub extend DialectSpec with Debug::{to_repr}

///|
/// What a backend can do beyond the four operations of `Driver`.
#derive(Eq)
pub(all) struct Capabilities {
  dialect : Dialect
  prepared_statements : Bool
  named_parameters : Bool
  server_cursors : Bool
  streaming_copy : Bool
  notifications : Bool
  transactions : Bool
  savepoints : Bool
  multiple_result_sets : Bool
  unsigned_integers : Bool
  returning : Bool
}

///|
pub fn Capabilities::for_dialect(dialect : Dialect) -> Capabilities {
  match dialect {
    Sqlite =>
      {
        dialect,
        prepared_statements: true,
        named_parameters: true,
        server_cursors: false,
        streaming_copy: false,
        notifications: false,
        transactions: true,
        savepoints: true,
        multiple_result_sets: false,
        unsigned_integers: false,
        returning: true,
      }
    Postgres =>
      {
        dialect,
        prepared_statements: true,
        named_parameters: true,
        server_cursors: true,
        streaming_copy: true,
        notifications: true,
        transactions: true,
        savepoints: true,
        multiple_result_sets: true,
        unsigned_integers: false,
        returning: true,
      }
    Mysql =>
      {
        dialect,
        prepared_statements: true,
        named_parameters: true,
        server_cursors: false,
        streaming_copy: false,
        notifications: false,
        transactions: true,
        savepoints: true,
        multiple_result_sets: true,
        unsigned_integers: true,
        returning: false,
      }
    Duckdb =>
      {
        dialect,
        prepared_statements: true,
        named_parameters: true,
        server_cursors: false,
        streaming_copy: false,
        notifications: false,
        transactions: true,
        savepoints: false,
        multiple_result_sets: false,
        unsigned_integers: true,
        returning: true,
      }
    Sqlserver =>
      {
        dialect,
        prepared_statements: true,
        named_parameters: true,
        server_cursors: false,
        streaming_copy: false,
        notifications: false,
        transactions: true,
        savepoints: true,
        multiple_result_sets: true,
        unsigned_integers: false,
        returning: true,
      }
    Clickhouse =>
      {
        dialect,
        prepared_statements: false,
        named_parameters: true,
        server_cursors: false,
        streaming_copy: false,
        notifications: false,
        transactions: false,
        savepoints: false,
        multiple_result_sets: false,
        unsigned_integers: true,
        returning: false,
      }
  }
}

///|
pub fn Capabilities::is_for(self : Capabilities, dialect : Dialect) -> Bool {
  self.dialect == dialect
}

///|
pub fn Capabilities::count(self : Capabilities) -> Int32 {
  let flags = [
    self.prepared_statements,
    self.named_parameters,
    self.server_cursors,
    self.streaming_copy,
    self.notifications,
    self.transactions,
    self.savepoints,
    self.multiple_result_sets,
    self.unsigned_integers,
    self.returning,
  ]
  let mut n = 0
  for flag in flags {
    if flag {
      n += 1
    }
  }
  n
}

///|
pub extend Capabilities with Eq::{not_equal, equal}
