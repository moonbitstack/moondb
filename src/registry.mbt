// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Open DSN scheme registry allowing synchronous and asynchronous drivers
/// (including third-party drivers) to register `scheme://...` openers.
pub struct DriverRegistry {
  priv sync_openers : Map[String, (String) -> &Driver raise DbError]
  priv async_openers : Map[String, async (String) -> &AsyncDriver raise DbError]
}

///|
/// Create an empty `DriverRegistry`.
pub fn DriverRegistry::new() -> DriverRegistry {
  { sync_openers: Map([]), async_openers: Map([]), }
}

///|
/// Register a synchronous `Driver` opener for a DSN `scheme` (case-insensitive).
pub fn DriverRegistry::register_sync(
  self : DriverRegistry,
  scheme : String,
  opener : (String) -> &Driver raise DbError,
) -> Unit {
  self.sync_openers[scheme.to_lower()] = opener
}

///|
/// Register an asynchronous `AsyncDriver` opener for a DSN `scheme` (case-insensitive).
pub fn DriverRegistry::register_async(
  self : DriverRegistry,
  scheme : String,
  opener : async (String) -> &AsyncDriver raise DbError,
) -> Unit {
  self.async_openers[scheme.to_lower()] = opener
}

///|
/// Whether a synchronous opener is registered for `scheme`.
pub fn DriverRegistry::has_sync(self : DriverRegistry, scheme : String) -> Bool {
  self.sync_openers.contains(scheme.to_lower())
}

///|
/// Whether an asynchronous opener is registered for `scheme`.
pub fn DriverRegistry::has_async(
  self : DriverRegistry,
  scheme : String,
) -> Bool {
  self.async_openers.contains(scheme.to_lower())
}

///|
/// Return all registered synchronous DSN schemes.
pub fn DriverRegistry::sync_schemes(self : DriverRegistry) -> Array[String] {
  let out : Array[String] = []
  for k, _ in self.sync_openers {
    out.push(k)
  }
  out
}

///|
/// Return all registered asynchronous DSN schemes.
pub fn DriverRegistry::async_schemes(self : DriverRegistry) -> Array[String] {
  let out : Array[String] = []
  for k, _ in self.async_openers {
    out.push(k)
  }
  out
}

///|
fn dsn_scheme(dsn : String) -> String raise DbError {
  match dsn.find("://") {
    Some(idx) if idx > 0 => dsn[:idx].to_owned().to_lower()
    _ => raise ConnectError("missing DSN scheme in: " + dsn)
  }
}

///|
/// Open a synchronous `Driver` by dispatching on the DSN `scheme://...`.
pub fn DriverRegistry::open_sync(
  self : DriverRegistry,
  dsn : String,
) -> &Driver raise DbError {
  let scheme = dsn_scheme(dsn)
  match self.sync_openers.get(scheme) {
    Some(open_fn) => open_fn(dsn)
    None => raise ConnectError("unknown sync driver scheme: " + scheme)
  }
}

///|
/// Open an asynchronous `AsyncDriver` by dispatching on the DSN `scheme://...`.
pub async fn DriverRegistry::open_async(
  self : DriverRegistry,
  dsn : String,
) -> &AsyncDriver raise DbError {
  let scheme = dsn_scheme(dsn)
  match self.async_openers.get(scheme) {
    Some(open_fn) => open_fn(dsn)
    None => raise ConnectError("unknown async driver scheme: " + scheme)
  }
}

///|
let default_registry : DriverRegistry = DriverRegistry::new()

///|
/// Register a synchronous driver on the default global DSN registry.
pub fn register_driver(
  scheme : String,
  opener : (String) -> &Driver raise DbError,
) -> Unit {
  default_registry.register_sync(scheme, opener)
}

///|
/// Register an asynchronous driver on the default global DSN registry.
pub fn register_async_driver(
  scheme : String,
  opener : async (String) -> &AsyncDriver raise DbError,
) -> Unit {
  default_registry.register_async(scheme, opener)
}

///|
/// Open a synchronous driver using the default global DSN registry.
pub fn open(dsn : String) -> &Driver raise DbError {
  default_registry.open_sync(dsn)
}

///|
/// Open an asynchronous driver using the default global DSN registry.
pub async fn open_async(dsn : String) -> &AsyncDriver raise DbError {
  default_registry.open_async(dsn)
}
