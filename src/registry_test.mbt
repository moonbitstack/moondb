// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "DriverRegistry dispatches sync drivers by case-insensitive DSN scheme" {
  let reg = @moondb.DriverRegistry::new()
  reg.register_sync("MockDB", _dsn => @moondb.MockDriver::new())
  assert_true(reg.has_sync("mockdb"))
  assert_true(reg.has_sync("MOCKDB"))
  assert_false(reg.has_sync("postgres"))
  assert_eq(reg.sync_schemes(), ["mockdb"])

  let drv = reg.open_sync("MOCKDB://memory")
  assert_true(drv.ping())
  drv.close()

  let missing = try {
    ignore(reg.open_sync("no-scheme"))
    ""
  } catch {
    e => e.to_string()
  }
  assert_eq(missing, "ConnectError: missing DSN scheme in: no-scheme")

  let unknown = try {
    ignore(reg.open_sync("sqlite://:memory:"))
    ""
  } catch {
    e => e.to_string()
  }
  assert_eq(unknown, "ConnectError: unknown sync driver scheme: sqlite")
}

///|
test "DriverRegistry tracks async driver registrations" {
  let reg = @moondb.DriverRegistry::new()
  reg.register_async("AsyncMock", _dsn => raise ConnectError("async mock"))
  assert_true(reg.has_async("asyncmock"))
  assert_eq(reg.async_schemes(), ["asyncmock"])
}

///|
test "global register_driver and open use default registry" {
  @moondb.register_driver("mockglobal", _dsn => @moondb.MockDriver::new())
  let drv = @moondb.open("mockglobal://local")
  assert_true(drv.ping())
  drv.close()
}
