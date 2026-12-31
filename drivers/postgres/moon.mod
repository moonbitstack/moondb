name = "moonbitstack/moonpostgres"

version = "0.9.2"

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
  "moonbitstack/moondb@0.6.1",
  "moonbitstack/moonvar@0.6.0",
  "moonbitstack/moonbase@0.9.0",
  "moonbitstack/mooncrypt@0.9.1",
  "moonbitstack/mooncred@0.12.1",
  "moonbitstack/moonnet@0.7.1",
  "moonbitstack/moontls@0.13.1",
  "moonbitstack/moonucd@0.4.1",
  "moonbitlang/async@0.22.11",
}

source = "src"
