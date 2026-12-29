// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Open DSN scheme registry for synchronous and asynchronous drivers.
struct DriverRegistry {
  sync_openers : Map[String, (String) -> &@spec.Driver raise @spec.DbError]
  async_openers : Map[
    String,
    async (String) -> &@spec.AsyncDriver raise @spec.DbError,
  ]
}

///|
pub fn DriverRegistry::new() -> DriverRegistry {
  { sync_openers: Map([]), async_openers: Map([]), }
}

///|
pub fn DriverRegistry::register_sync(
  self : DriverRegistry,
  scheme : String,
  opener : (String) -> &@spec.Driver raise @spec.DbError,
) -> Unit {
  self.sync_openers[scheme.to_lower()] = opener
}

///|
pub fn DriverRegistry::register_async(
  self : DriverRegistry,
  scheme : String,
  opener : async (String) -> &@spec.AsyncDriver raise @spec.DbError,
) -> Unit {
  self.async_openers[scheme.to_lower()] = opener
}

///|
pub fn DriverRegistry::has_sync(self : DriverRegistry, scheme : String) -> Bool {
  self.sync_openers.contains(scheme.to_lower())
}

///|
pub fn DriverRegistry::has_async(
  self : DriverRegistry,
  scheme : String,
) -> Bool {
  self.async_openers.contains(scheme.to_lower())
}

///|
pub fn DriverRegistry::sync_schemes(self : DriverRegistry) -> Array[String] {
  let out : Array[String] = []
  for k, _ in self.sync_openers {
    out.push(k)
  }
  out
}

///|
pub fn DriverRegistry::async_schemes(self : DriverRegistry) -> Array[String] {
  let out : Array[String] = []
  for k, _ in self.async_openers {
    out.push(k)
  }
  out
}

///|
fn dsn_scheme(dsn : String) -> String raise @spec.DbError {
  match dsn.find("://") {
    Some(idx) if idx > 0 => dsn[:idx].to_owned().to_lower()
    _ => raise @spec.ConnectError("missing DSN scheme in: " + dsn)
  }
}

///|
pub fn DriverRegistry::open_sync(
  self : DriverRegistry,
  dsn : String,
) -> &@spec.Driver raise @spec.DbError {
  let scheme = dsn_scheme(dsn)
  match self.sync_openers.get(scheme) {
    Some(open_fn) => open_fn(dsn)
    None => raise @spec.ConnectError("unknown sync driver scheme: " + scheme)
  }
}

///|
pub async fn DriverRegistry::open_async(
  self : DriverRegistry,
  dsn : String,
) -> &@spec.AsyncDriver raise @spec.DbError {
  let scheme = dsn_scheme(dsn)
  match self.async_openers.get(scheme) {
    Some(open_fn) => open_fn(dsn)
    None => raise @spec.ConnectError("unknown async driver scheme: " + scheme)
  }
}

///|
let default_registry : DriverRegistry = DriverRegistry::new()

///|
pub fn register_driver(
  scheme : String,
  opener : (String) -> &@spec.Driver raise @spec.DbError,
) -> Unit {
  default_registry.register_sync(scheme, opener)
}

///|
pub fn register_async_driver(
  scheme : String,
  opener : async (String) -> &@spec.AsyncDriver raise @spec.DbError,
) -> Unit {
  default_registry.register_async(scheme, opener)
}

///|
pub fn open(dsn : String) -> &@spec.Driver raise @spec.DbError {
  default_registry.open_sync(dsn)
}

///|
pub async fn open_async(dsn : String) -> &@spec.AsyncDriver raise @spec.DbError {
  default_registry.open_async(dsn)
}
