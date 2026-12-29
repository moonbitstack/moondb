// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Zero-dependency lifecycle observer hook for connections, pools, queries,
/// and transactions. Layer-5 telemetry stacks (`moontel`) bridge onto this
/// trait without pulling tracing dependencies into `L4`.
pub(open) trait Observer {
  fn on_connect(Self, String) -> Unit = _
  fn on_acquire(Self, Int64, Bool) -> Unit = _
  fn on_query_start(Self, String, Int32) -> Unit = _
  fn on_query_end(Self, String, Int64, @spec.DbError?) -> Unit = _
  fn on_tx_begin(Self, @spec.TxOptions) -> Unit = _
  fn on_tx_commit(Self) -> Unit = _
  fn on_tx_rollback(Self) -> Unit = _
}

///|
impl Observer with fn on_connect(_self : Self, _dialect : String) -> Unit {
  ()
}

///|
impl Observer with fn on_acquire(_self : Self, _wait_ms : Int64, _reused : Bool) -> Unit {
  ()
}

///|
impl Observer with fn on_query_start(
  _self : Self,
  _sql : String,
  _param_count : Int32,
) -> Unit {
  ()
}

///|
impl Observer with fn on_query_end(
  _self : Self,
  _sql : String,
  _elapsed_ms : Int64,
  _err : @spec.DbError?,
) -> Unit {
  ()
}

///|
impl Observer with fn on_tx_begin(_self : Self, _opts : @spec.TxOptions) -> Unit {
  ()
}

///|
impl Observer with fn on_tx_commit(_self : Self) -> Unit {
  ()
}

///|
impl Observer with fn on_tx_rollback(_self : Self) -> Unit {
  ()
}

///|
/// Default no-op observer.
pub struct NoopObserver {}

///|
pub fn NoopObserver::new() -> NoopObserver {
  NoopObserver::{ }
}

///|
pub impl Observer for NoopObserver
