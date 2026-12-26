name = "moonbitstack/moontidb"

version = "0.2.4"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "tidb",
  "mysql",
  "distributed",
  "sql",
  "driver",
  "database",
  "htap",
  "moondb",
  "mysql-protocol",
]

description = "TiDB for moondb — the moonmysql wire protocol, with the server's own capability report and version detection."

preferred_target = "native"

import {
  "moonbitstack/moondb@0.5.3",
  "moonbitstack/moonmysql@0.9.3",
  "moonbitlang/async@0.22.11",
  "moonbitstack/moontls@0.12.1",
}

source = "src"
