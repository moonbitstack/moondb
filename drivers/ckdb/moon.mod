name = "moonbitstack/moonckdb"

version = "0.2.1"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "cockroachdb",
  "postgres",
  "distributed",
  "sql",
  "driver",
  "database",
  "moondb",
  "pgwire",
]

description = "CockroachDB for moondb — the moonpostgres wire protocol, with the server's own capability report and version detection."

preferred_target = "native"

import {
  "moonbitstack/moondb@0.5.1",
  "moonbitstack/moonpostgres@0.8.1",
  "moonbitlang/async@0.22.11",
  "moonbitstack/moontls@0.11.0",
}

source = "src"
