name = "moonbitstack/moonpostgres"

version = "0.8.1"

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
  "moonbitstack/moondb@0.5.1",
  "moonbitstack/moonvar@0.4.0",
  "moonbitstack/moonbase@0.7.0",
  "moonbitstack/mooncrypt@0.7.0",
  "moonbitstack/mooncred@0.10.0",
  "moonbitstack/moonnet@0.5.0",
  "moonbitstack/moontls@0.11.0",
  "moonbitstack/moonucd@0.3.0",
  "moonbitlang/async@0.22.11",
}

source = "src"
