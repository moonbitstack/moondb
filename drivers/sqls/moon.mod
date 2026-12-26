name = "moonbitstack/moonsqls"

version = "0.2.3"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "sqlserver",
  "mssql",
  "tds",
  "sql",
  "driver",
  "database",
  "moondb",
  "tiberius",
]

description = "SQL Server for moondb — the TDS protocol, spoken directly in pure MoonBit, with TLS through moontls."

preferred_target = "native"

import {
  "moonbitstack/moondb@0.5.3",
  "moonbitstack/moontls@0.12.1",
  "moonbitstack/mooncred@0.11.1",
  "moonbitstack/moonvar@0.5.0",
  "moonbitlang/async@0.22.11",
}

source = "src"
