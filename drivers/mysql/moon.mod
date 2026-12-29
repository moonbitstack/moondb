name = "moonbitstack/moonmysql"

version = "0.10.0"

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
  "mysql2",
]

description = "Pure-MoonBit MySQL wire-protocol driver implementing @moondb.Driver — no C, like PyMySQL."

preferred_target = "native"

import {
  "moonbitstack/moonbase@0.8.0",
  "moonbitstack/mooncrypt@0.8.0",
  "moonbitstack/mooncred@0.11.1",
  "moonbitstack/moondb@0.6.0",
  "moonbitstack/moonvar@0.5.0",
  "moonbitstack/moonnet@0.6.1",
  "moonbitstack/moontls@0.12.1",
  "moonbitlang/async@0.22.11",
}

source = "src"
