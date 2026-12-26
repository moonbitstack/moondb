name = "moonbitstack/moondb"

version = "0.5.3"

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
  "sqlx",
  "sqlalchemy-core",
  "asyncpg",
]

description = "The standard database-access interface for MoonBit — the driver↔query-layer contract, transliterated from Go's database/sql/driver and Python's DB-API 2.0. ORMs (moonorm) build on it; drivers (moonsqlite / moonpostgres / moonmysql) implement it."

preferred_target = "wasm-gc"

import {
  "moonbitstack/moondate@0.4.0",
  "moonbitstack/moonpool@0.6.2",
  "moonbitstack/moonward@0.4.2",
  "moonbitstack/moonnum@0.6.1",
  "moonbitstack/moonuuid@0.3.2",
  "moonbitstack/mooncsv@0.3.0",
  "moonbitlang/async@0.22.11",
}

source = "src"
