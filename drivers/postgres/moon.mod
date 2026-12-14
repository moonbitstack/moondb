name = "moonbitstack/moonpostgres"

version = "0.7.4"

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
  "moonbit",
]

description = "Pure-MoonBit PostgreSQL wire-protocol driver implementing @moondb.AsyncDriver — no C, like asyncpg."

preferred_target = "native"

import {
  "moonbitstack/moondb@0.4.2",
  "moonbitstack/moonvar@0.3.3",
  "moonbitstack/moonbase@0.5.3",
  "moonbitstack/mooncrypt@0.5.3",
  "moonbitstack/mooncred@0.9.0",
  "moonbitstack/moonnet@0.4.0",
  "moonbitstack/moontls@0.10.6",
  "moonbitstack/moonucd@0.2.2",
  "moonbitlang/async@0.22.11",
}

source = "src"
