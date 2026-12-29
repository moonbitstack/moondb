// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Connection-level pragma and cache configuration presets for SQLite.
#derive(Eq, Debug)
pub(all) struct SqliteConfig {
  journal_mode : String?
  busy_timeout_ms : Int32?
  foreign_keys : Bool
  synchronous : String?
  stmt_cache_capacity : Int32
}

///|
pub fn SqliteConfig::default() -> SqliteConfig {
  {
    journal_mode: None,
    busy_timeout_ms: None,
    foreign_keys: false,
    synchronous: None,
    stmt_cache_capacity: 64,
  }
}

///|
/// Recommended preset for concurrent file-backed databases: WAL journal mode,
/// `busy_timeout`, `foreign_keys = ON`, and `synchronous = NORMAL`.
pub fn SqliteConfig::wal(busy_timeout_ms~ : Int32 = 5000) -> SqliteConfig {
  {
    journal_mode: Some("WAL"),
    busy_timeout_ms: Some(busy_timeout_ms),
    foreign_keys: true,
    synchronous: Some("NORMAL"),
    stmt_cache_capacity: 64,
  }
}

///|
/// Render this configuration as a semicolon-separated PRAGMA script.
pub fn SqliteConfig::to_script(self : SqliteConfig) -> String {
  let parts : Array[String] = []
  if self.foreign_keys {
    parts.push("PRAGMA foreign_keys = ON")
  }
  match self.journal_mode {
    Some(mode) => parts.push("PRAGMA journal_mode = " + mode)
    None => ()
  }
  match self.busy_timeout_ms {
    Some(ms) => {
      let clamped = if ms < 0 { 0 } else { ms }
      parts.push("PRAGMA busy_timeout = " + clamped.to_string())
    }
    None => ()
  }
  match self.synchronous {
    Some(mode) => parts.push("PRAGMA synchronous = " + mode)
    None => ()
  }
  parts.join("; ")
}

///|
pub extend SqliteConfig with Eq::{equal, not_equal}

///|
pub extend SqliteConfig with Debug::{to_repr}
