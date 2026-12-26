name = "moonbitstack/moonpostgres"

version = "0.8.3"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "postgres",
  "postgresql",
  "cockroachdb",
  "pg",
  "driver",
  "database",
  "sql",
  "wire-protocol",
  "protocol",
  "client",
  "async",
  "scram",
  "tls",
  "copy",
  "listen-notify",
  "prepared-statement",
  "asyncpg",
  "moondb",
  "wire",
  "pgx",
]

description = "Pure-MoonBit PostgreSQL wire-protocol driver implementing @moondb.AsyncDriver — no C, like asyncpg."

preferred_target = "native"

import {
  "moonbitstack/moondb@0.5.3",
  "moonbitstack/moonvar@0.5.0",
  "moonbitstack/moonbase@0.8.0",
  "moonbitstack/mooncrypt@0.8.0",
  "moonbitstack/mooncred@0.11.1",
  "moonbitstack/moonnet@0.6.1",
  "moonbitstack/moontls@0.12.1",
  "moonbitstack/moonucd@0.3.0",
  "moonbitlang/async@0.22.11",
}

source = "src"
