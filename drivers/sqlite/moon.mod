name = "moonbitstack/moonsqlite"

version = "0.5.2"

readme = "README.md"

repository = "https://github.com/moonbitstack/moondb"

license = "Apache-2.0"

keywords = [
  "sqlite",
  "sqlite3",
  "driver",
  "database",
  "sql",
  "embedded",
  "ffi",
  "native",
  "moondb",
  "moonorm",
  "wasm",
  "webassembly",
  "browser",
  "node",
  "javascript",
  "better-sqlite3",
]

description = "SQLite for moondb: the vendored amalgamation on native, SQLite's official WebAssembly build on js, one driver for both."

preferred_target = "native"

import {
  "moonbitstack/moondb@0.5.2",
  "moonbitlang/async@0.22.11",
}

source = "src"
