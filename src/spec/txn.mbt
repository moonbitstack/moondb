// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// SQL standard transaction isolation level plus `[MS-TDS]` `Snapshot`.
#derive(Eq, Debug)
pub(all) enum IsolationLevel {
  ReadUncommitted
  ReadCommitted
  RepeatableRead
  Serializable
  Snapshot
}

///|
pub extend IsolationLevel with Eq::{equal, not_equal}

///|
pub extend IsolationLevel with Debug::{to_repr}

///|
pub fn IsolationLevel::sql_name(self : IsolationLevel) -> String {
  match self {
    ReadUncommitted => "READ UNCOMMITTED"
    ReadCommitted => "READ COMMITTED"
    RepeatableRead => "REPEATABLE READ"
    Serializable => "SERIALIZABLE"
    Snapshot => "SNAPSHOT"
  }
}

///|
/// Transaction access mode.
#derive(Eq, Debug)
pub(all) enum AccessMode {
  ReadWrite
  ReadOnly
}

///|
pub extend AccessMode with Eq::{equal, not_equal}

///|
pub extend AccessMode with Debug::{to_repr}

///|
/// Options passed to `Driver::begin_with` / `AsyncDriver::begin_with`.
#derive(Eq, Debug)
pub(all) struct TxOptions {
  isolation : IsolationLevel?
  access : AccessMode
  deferrable : Bool
}

///|
pub extend TxOptions with Eq::{equal, not_equal}

///|
pub extend TxOptions with Debug::{to_repr}

///|
pub fn TxOptions::default() -> TxOptions {
  { isolation: None, access: ReadWrite, deferrable: false, }
}

///|
pub fn TxOptions::read_only(isolation? : IsolationLevel) -> TxOptions {
  { isolation, access: ReadOnly, deferrable: false, }
}

///|
pub fn TxOptions::serializable(access~ : AccessMode = ReadWrite) -> TxOptions {
  { isolation: Some(Serializable), access, deferrable: false, }
}

///|
pub fn TxOptions::snapshot() -> TxOptions {
  { isolation: Some(Snapshot), access: ReadWrite, deferrable: false, }
}
