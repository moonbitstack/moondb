name = "moonbitstack/moonckdb"

version = "0.3.1"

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
  "moonbitstack/moondb@0.6.1",
  "moonbitstack/moonpostgres@0.9.2",
  "moonbitstack/moondate@0.6.1",
  "moonbitstack/moonward@0.5.1",
  "moonbitlang/async@0.22.11",
  "moonbitstack/moontls@0.13.1",
}

source = "src"
