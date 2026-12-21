name = "moonbitstack/moonmysql"

version = "0.8.7"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "mysql",
  "mariadb",
  "tidb",
  "driver",
  "database",
  "sql",
  "wire-protocol",
  "protocol",
  "client",
  "tls",
  "caching-sha2-password",
  "prepared-statement",
  "async",
  "pool",
  "pymysql",
  "moondb",
  "wire",
  "moonbit",
]

description = "Pure-MoonBit MySQL wire-protocol driver implementing @moondb.Driver — no C, like PyMySQL."

preferred_target = "native"

import {
  "moonbitstack/moonbase@0.6.0",
  "moonbitstack/mooncrypt@0.5.5",
  "moonbitstack/mooncred@0.9.3",
  "moonbitstack/moondb@0.4.6",
  "moonbitstack/moonvar@0.3.5",
  "moonbitstack/moonnet@0.4.3",
  "moonbitstack/moontls@0.10.9",
  "moonbitlang/async@0.22.11",
}

source = "src"
