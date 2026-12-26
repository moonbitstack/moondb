name = "moonbitstack/moonchdb"

version = "0.2.3"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "clickhouse",
  "olap",
  "analytics",
  "columnar",
  "driver",
  "database",
  "sql",
  "http",
  "rowbinary",
  "moondb",
  "clickhouse-connect",
]

description = "ClickHouse driver for moondb — the HTTP interface, RowBinary results and server-side query parameters, in pure MoonBit."

preferred_target = "native"

import {
  "moonbitstack/moondb@0.5.3",
  "moonbitstack/moonurl@0.4.2",
  "moonbitstack/moonvar@0.5.0",
  "moonbitlang/async@0.22.11",
}

source = "src"
