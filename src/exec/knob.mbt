// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Connection-level execution limits configured via `@moonknob`.
#derive(Eq, Debug)
pub(all) struct ConnLimits {
  stmt_cache_capacity : Int32
  query_timeout_ms : Int64
  max_row_bytes : Int32
}

///|
pub extend ConnLimits with Eq::{equal, not_equal}

///|
pub extend ConnLimits with Debug::{to_repr}

///|
pub fn ConnLimits::default() -> ConnLimits {
  { stmt_cache_capacity: 64, query_timeout_ms: 0L, max_row_bytes: 0, }
}

///|
/// Resolve `ConnLimits` using three-layer `@moonknob.Merge` (`Preset < config < flat`).
#callsite(autofill(loc))
pub fn ConnLimits::resolve(
  config? : ConnLimits,
  stmt_cache_capacity? : Int32,
  query_timeout_ms? : Int64,
  max_row_bytes? : Int32,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[ConnLimits] = Ignore,
  loc~ : SourceLoc,
) -> ConnLimits {
  let base = match config {
    Some(c) => c
    None => ConnLimits::default()
  }
  let m = @moonknob.Merge::new(wins)
  let merged : ConnLimits = {
    stmt_cache_capacity: m.pick(
      "stmt_cache_capacity",
      base.stmt_cache_capacity,
      stmt_cache_capacity,
    ),
    query_timeout_ms: m.pick(
      "query_timeout_ms",
      base.query_timeout_ms,
      query_timeout_ms,
    ),
    max_row_bytes: m.pick("max_row_bytes", base.max_row_bytes, max_row_bytes),
  }
  m.settle(clash, base, merged, "ConnLimits", loc~)
}

///|
/// Production connection pool configuration resolved via `@moonknob.Merge`.
#derive(Eq, Debug)
pub(all) struct PoolConfig {
  min_idle : Int32
  max_size : Int32
  overflow : Int32
  max_lifetime_ms : Int64
  max_idle_time_ms : Int64
  acquire_timeout_ms : Int64
  pre_ping : Bool
  limits : ConnLimits
}

///|
pub extend PoolConfig with Eq::{equal, not_equal}

///|
pub extend PoolConfig with Debug::{to_repr}

///|
pub fn PoolConfig::default() -> PoolConfig {
  {
    min_idle: 0,
    max_size: 10,
    overflow: 0,
    max_lifetime_ms: 0L,
    max_idle_time_ms: 0L,
    acquire_timeout_ms: 0L,
    pre_ping: false,
    limits: ConnLimits::default(),
  }
}

///|
/// Resolve `PoolConfig` using three-layer `@moonknob.Merge` (`Preset < config < flat`).
#callsite(autofill(loc))
pub fn PoolConfig::resolve(
  config? : PoolConfig,
  min_idle? : Int32,
  max_size? : Int32,
  overflow? : Int32,
  max_lifetime_ms? : Int64,
  max_idle_time_ms? : Int64,
  acquire_timeout_ms? : Int64,
  pre_ping? : Bool,
  stmt_cache_capacity? : Int32,
  query_timeout_ms? : Int64,
  max_row_bytes? : Int32,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[PoolConfig] = Ignore,
  loc~ : SourceLoc,
) -> PoolConfig {
  let base = match config {
    Some(c) => c
    None => PoolConfig::default()
  }
  let m = @moonknob.Merge::new(wins)
  let limits = ConnLimits::resolve(
    config=base.limits,
    stmt_cache_capacity?,
    query_timeout_ms?,
    max_row_bytes?,
    wins~,
    loc~,
  )
  let merged : PoolConfig = {
    min_idle: m.pick("min_idle", base.min_idle, min_idle),
    max_size: m.pick("max_size", base.max_size, max_size),
    overflow: m.pick("overflow", base.overflow, overflow),
    max_lifetime_ms: m.pick(
      "max_lifetime_ms",
      base.max_lifetime_ms,
      max_lifetime_ms,
    ),
    max_idle_time_ms: m.pick(
      "max_idle_time_ms",
      base.max_idle_time_ms,
      max_idle_time_ms,
    ),
    acquire_timeout_ms: m.pick(
      "acquire_timeout_ms",
      base.acquire_timeout_ms,
      acquire_timeout_ms,
    ),
    pre_ping: m.pick("pre_ping", base.pre_ping, pre_ping),
    limits,
  }
  m.settle(clash, base, merged, "PoolConfig", loc~)
}
