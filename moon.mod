name = "moonbitstack/moondb"

version = "0.4.4"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "database",
  "db",
  "sql",
  "driver",
  "interface",
  "db-api",
  "dbapi",
  "pep249",
  "database-sql",
  "connection-pool",
  "pool",
  "transaction",
  "prepared-statement",
  "blocking",
  "adapter",
  "conformance",
  "async",
  "sqlite",
  "postgres",
  "postgresql",
  "mysql",
  "mariadb",
  "moonbit",
]

description = "The standard database-access interface for MoonBit — the driver↔query-layer contract, transliterated from Go's database/sql/driver and Python's DB-API 2.0. ORMs (moonorm) build on it; drivers (moonsqlite / moonpostgres / moonmysql) implement it."

preferred_target = "wasm-gc"

import {
  "moonbitstack/moondate@0.2.3",
  "moonbitstack/moonpool@0.5.0",
  "moonbitstack/moonward@0.3.3",
  "moonbitstack/moonnum@0.4.2",
  "moonbitstack/moonuuid@0.2.3",
  "moonbitstack/mooncsv@0.0.1",
  "moonbitlang/async@0.22.11",
}

source = "src"
