---
name: moondb
description: Use when writing MoonBit code that talks to SQLite, PostgreSQL or MySQL through the moondb interface — running queries, binding values by name, reusing a prepared statement, nesting transactions, asking a backend what it supports, reading a result in the binary format, sending a value larger than a packet, handing a blocking driver to async code, or checking a new backend against the contract. Covers the Driver/AsyncDriver contract, Stmt, Txn, Dialect, Capabilities, the blocking bridge and the conformance matrix.
---

# moondb

`moonbitstack/moondb` is the interface layer between MoonBit query code and a
database driver. It defines `Value`, `Row`, `Driver`, `AsyncDriver`, `Stmt`,
`Txn`, `Dialect` and `Capabilities`; the drivers (`moonsqlite`,
`moonpostgres`, `moonmysql`, `moonchdb`, `moonduckdb`) implement them, and the
servers that borrow a protocol but not its SQL get a package of their own
(`moonckdb` for CockroachDB, `moontidb` for TiDB). Code written against `Driver`
runs on all of them.

`moonsqlite` and `moonduckdb` also compile for the js target, where they run the
engine's own WebAssembly build instead of a linked one. The type, the methods and
the trait are the same; only `open` is `async` there, because instantiating a
module is a promise. The engine is fetched before the run
(`scripts/fetch_engine.sh`, and `fetch_wasm_engine.sh` for DuckDB) and never
shipped in the package; `MOONSQLITE_ENGINE` / `MOONDUCKDB_ENGINE` name it.

## Install and import

```bash
moon add moonbitstack/moondb
moon add moonbitstack/moonsqlite       # or moonpostgres / moonmysql
```

Each driver package opens its own connection. This block names the three entry
points; it is not compiled here, because this package does not depend on them.

<!-- nocheck -->
```moonbit
let db = @sqlite.SqliteDriver::open(":memory:")
// or: @postgres.PgConn::connect(host, port, user, password, database)
// or: @mysql.MysqlDriver::new(user="app", password="secret", database="app")
```

A wire driver is asynchronous: `PgConn` and `MysqlConn` implement
`@moondb.AsyncDriver`, so every call is awaited. `MysqlDriver` (the synchronous
adapter) reconnects per call, so it cannot hold a transaction — use `MysqlConn`
for that.

Everything below is written against `@moondb.MockDriver`, the reference driver
that ships in this package, so the examples compile as written. Substitute a real
driver and the same code runs against a database.

```moonbit
let db = @moondb.MockDriver::new()
```

## Run a statement

Values travel as an ordered `Array[Value]`, never spliced into the SQL text. The
placeholder spelling is the backend's (`?` for SQLite and MySQL, `$1` for
PostgreSQL).

```moonbit
let inserted = db.execute("INSERT INTO hero (id, name) VALUES (?, ?)", [
  @moondb.Value::Int(1), @moondb.Value::Text("Nova"),
])
let rows = db.query("SELECT id, name FROM hero WHERE id > ?", [
  @moondb.Value::Int(0),
])
let id = rows[0].int(0) // typed accessor; raises TypeError on a mismatch
```

Read a nullable column as an option, or by name:

```moonbit
let row : @moondb.Row = {
  columns: ["id", "age"],
  values: [@moondb.Value::Int(1), @moondb.Value::Null],
}
let age : Int? = row.read_by("age")
let name = row.text(0)
```

Stream instead of materialising when the result is large:

```moonbit
let cursor = db.query_stream("SELECT id FROM hero", [])
while cursor.next() is Some(cell) {
  // one row at a time
}
cursor.close()
```

## Bind by name

`rewrite_named` turns `:name` into the backend's spelling and records the slot
order. It is a lexer, not a replace: literals, quoted identifiers, comments,
`$tag$` bodies, `::` casts and `arr[1:3]` slices are left alone.

```moonbit
let q = @moondb.rewrite_named(
  "SELECT * FROM hero WHERE id = :id AND realm = :realm",
  db.dialect(),
)
let args : Map[String, @moondb.Value] = Map([])
args.set("id", @moondb.Value::Int(7))
args.set("realm", @moondb.Value::Text("north"))
let named = db.query(q.sql, q.bind(args))
```

A driver's `prepare` does the same rewrite itself, so a prepared handle takes a
map directly through `bind_named`.

## Prepare once, run many times

```moonbit
let stmt = db.prepare("INSERT INTO hero (id, name) VALUES (:id, :name)")
let slots : Map[String, @moondb.Value] = Map([])
slots.set("id", @moondb.Value::Int(1))
slots.set("name", @moondb.Value::Text("Nova"))
stmt.bind_named(slots)
stmt.execute() |> ignore
stmt.close()
```

`query_stream` on a statement streams its rows; `close` releases the server-side
handle and a later call on it raises `Closed`.

## Nest transactions

`Txn::run` opens a transaction at depth zero and a savepoint deeper, so an inner
failure undoes only its own level. `AsyncTxn` is the awaited twin.

```moonbit
let tx = @moondb.Txn::new(db)
tx.run(fn(tx) raise @moondb.DbError {
  tx.driver().execute("INSERT INTO hero VALUES (?, ?)", [
    @moondb.Value::Int(1), @moondb.Value::Text("Nova"),
  ])
  |> ignore
})
```

## Ask before you emit SQL

`db.dialect()` spells a placeholder; `db.capabilities()` reports prepared
statements, named parameters, server cursors, streaming `COPY`, savepoints,
multiple result sets, unsigned 64-bit integers and `RETURNING` — for the driver
in hand, not for the server software in general.

```moonbit
if db.capabilities().server_cursors {
  // PostgreSQL: DECLARE/FETCH a batch at a time
} else {
  // fall back to query_stream
}
```

## Two things the drivers do beyond the trait

Both are driver calls, not part of `Driver`: they change how a value crosses the
wire, not what the contract can express. Neither needs anything from the caller
beyond the argument.

<!-- nocheck -->
```moonbit
// moonpostgres: results are text by default; `binary = true` asks for the binary
// format, chosen per column from its type. int4, int8, numeric, uuid, bytea, the
// date and time types, json and arrays come back binary; float4 and timestamptz
// stay text, because their binary form would not read back as the same value.
let rows = pg.query("SELECT id, at FROM hero", [], binary = true)

// moonmysql: a parameter of a mebibyte or more is streamed with
// COM_STMT_SEND_LONG_DATA instead of riding inside the execute packet, so a value
// larger than `max_allowed_packet` still binds. Nothing to opt into.
mysql.execute("INSERT INTO asset VALUES (?, ?)", [
  @moondb.Value::Int(1), @moondb.Value::Blob(raw),
])
```

On PostgreSQL, the first binary use of a SQL text costs one extra round trip, because
the column types have to be described before the bind can choose a format for each.
The types are remembered per statement, so later calls with the same text bind
straight away; a prepared handle — `conn.prepare_stmt(sql, binary = true)` —
describes once at prepare time and pays nothing per run.

## When the code is async and the driver is not

A checkpoint store or a retrieval index is written against `AsyncDriver`; an
embedded backend implements `Driver`. Wrap it once and hand it over — do not write
your own adapter, and do not force the backend to become async.

<!-- nocheck -->
```moonbit
let db = @blocking.Blocking::new(@sqlite.SqliteDriver::open("state.db"))
let store = @state.store(db)          // anything that takes an AsyncDriver
```

The bridge keeps the driver's own prepared handle and live cursor, and reports the
real dialect and capabilities. The call runs on the task's thread, so it suits a
backend answering from a local file, not one answering over a socket. It does not
serialise: one connection per task, or an `@apool.AsyncPool`.

## Check a new backend against the contract

`@conformance` runs the contract as a case matrix — connect, bind and read back,
prepare, transact, nest through a savepoint, every `Value` case the dialect has a
column for, and the classification of two failures — and hands back a report
instead of aborting on the first problem.

<!-- nocheck -->
```moonbit
let report = @conformance.check_blocking(@sqlite.SqliteDriver::open(":memory:"))
println(report.summary())        // "12 passed, 0 skipped, 0 failed"
for line in report.failures() {  // one line per case the backend did not honour
  println(line)
}
```

`check` takes an `AsyncDriver`; `check_blocking` takes a `Driver` and runs it
through the bridge. A feature the driver reports as absent is recorded as skipped
with its reason — a skip is not a pass, so print `report.skips()` too when a run
comes back cleaner than expected.

## ClickHouse, and why it answers differently

`moonchdb` speaks the server's HTTP interface: one statement per request, the
query in the body, the values beside it. It is an `AsyncDriver` like the wire drivers,
and it reports what the engine cannot do through `capabilities` — so check before you
rely on it.

<!-- nocheck -->
```moonbit
let db = @clickhouse.ClickHouseConn::connect("127.0.0.1", user="default")
db.execute("CREATE TABLE hero (id Int32, name String) ENGINE = Memory", []) |> ignore
db.execute("INSERT INTO hero VALUES (?, ?)", [Int(1), Text("Nova")]) |> ignore
let rows = db.query("SELECT name FROM hero WHERE id = ?", [Int(1)])
```

- **`?` becomes `{p1:Type}`.** The driver picks the type from the bound case, so bind an
  `Int` for an `Int32` column and an `Int64` for an `Int64` one; a mismatch is the
  server's error, not a silent cast.
- **No transactions.** `capabilities().transactions` is false and `begin`/`commit`/
  `rollback` do nothing. Do not wrap several statements in one and expect atomicity.
- **Nothing is prepared.** `prepare` re-sends the text with new values, which is what
  the interface does anyway.
- **A `String` column is bytes.** It reads back as `Text` when the bytes are UTF-8 and
  as `Blob` when they are not — do not assume text.

## Which server, not just which protocol

A driver tells you the dialect; it cannot tell you the server, because two servers can
answer the same wire protocol. When that distinction matters — it does for `LISTEN`, for
stored procedures and for savepoints — the package for that server answers it:

<!-- nocheck -->
```moonbit
let conn = @moonckdb.connect("127.0.0.1", 26257, "root", "", "defaultdb")
let caps = @moonckdb.capabilities_for(@moonckdb.server_of(conn))
if !caps.notifications {
  // poll instead of waiting for NOTIFY
}
```

`moonsqls` reaches SQL Server over TDS: `SqlServerConn::connect` negotiates encryption in
prelogin, runs the handshake through `moontls`, and binds `?` parameters through an RPC to
`sp_executesql` (they become `@p1`, `@p2`, never text). Two things are its own: TLS carries
the whole TDS packet once it is on, and a transaction's descriptor has to be repeated on
every request inside it — both handled for you, but worth knowing when reading a trace.

Three of its calls are its own, beyond the contract:

<!-- nocheck -->
```moonbit
// A statement prepared once compiles on the server; later runs send only the handle and
// the values. `capabilities().prepared_statements` is true.
let stmt = conn.prepare("INSERT INTO hero (id, name) VALUES (?, ?)")
stmt.bind([@moondb.Int(1), @moondb.Text("Nova")])
stmt.execute() |> ignore
stmt.close()  // releases the server-side plan

// Rows travel in TDS's bulk-load format: one round trip for the whole batch.
let copied = conn.bulk_copy("hero", ["id", "name"], [
  [@moondb.Int(2), @moondb.Text("Ivan")],
])

// TDS 8.0: TLS starts before the first TDS byte and the login announces version 8.0.
let strict = @moonsqls.SqlServerConn::connect(
  "db.internal", 1433, "sa", password, "app", strict=true,
)
```

`bulk_copy` infers each column's type from the first value in it and declares it wider than
the destination — `bigint` for an integer, `nvarchar(max)` for a string — so the server
converts and a later row cannot overflow a width an earlier one chose.

`moonduckdb` is the embedded analytical engine: `Driver`, a `Duckdb` dialect, real
transactions, no savepoints, and the engine loaded at run time — `MOONDUCKDB_LIBRARY`
points at `libduckdb.so` or `duckdb.dll`, and `drivers/duckdb/scripts/fetch_engine.sh`
fetches the pinned release.

## Bulk COPY (CSV / TSV)

Use `copy_encode_rows`, `copy_decode_rows`, `CopyOptions` (`CopyFormat::Csv` / `CopyFormat::Tsv`), and `CopyStreamDecoder` to encode or stream-decode `Row` batches without a database round-trip (`src/examples/05_csv_copy`):

```moonbit
let copy_cols = ["id", "name"]
let copy_rows : Array[@moondb.Row] = [
  { columns: copy_cols, values: [@moondb.Value::Int(1), @moondb.Value::Text("Nova")] },
]
let csv_text = @moondb.copy_encode_rows(copy_cols, copy_rows[:])
let parsed_rows = @moondb.copy_decode_rows(csv_text)
assert_eq(parsed_rows.length(), 1)
let stream_dec = @moondb.CopyStreamDecoder::new(options=@moondb.CopyOptions::csv())
let out_rows = stream_dec.push(b"id,name\n1,Nova\n")
assert_eq(out_rows.length() + stream_dec.finish().length(), 1)
```

## Gotchas

- `execute` is for statements that return no rows; a row-returning statement
  through `execute` raises on MySQL and PostgreSQL. Use `query`.
- Typed accessors are strict: `row.int(i)` on a `NULL` raises. Read a nullable
  column as `T?` with `row.read(i)`.
- `Postgres`/`Mysql` connections are single-pipeline: drain or close a cursor or
  a `COPY` stream before the next statement, or the next call raises.
- A `Stmt`, a `Txn` and a cursor belong to the connection that made them. Closing
  the connection first makes them raise `Closed`.
- `Txn::run` takes a body that raises `@moondb.DbError`; do not call `assert_*`
  inside it (those raise `Error` and widen the body's error type).
- Binary results and text results are the same values by construction on
  PostgreSQL; on MySQL a `FLOAT` column is the one type whose two protocols differ,
  because the text protocol renders six significant digits. Read `FLOAT` through a
  prepared statement when the exact 32-bit value matters.
- SQLite has no SQLSTATE: its failures are classified from the engine's result code on the
  table Python's `sqlite3` uses. A constraint violation is `Integrity`; a syntax error is
  `Operational`, not `Programming` — that is what Python raises, and matching it is the
  point. Branch on `kind()`, not on which error case the driver chose.
- A statement handed more values than it has placeholders raises. SQLite would otherwise
  bind what it can and run the statement with fewer values than were passed.


## Formal invariants & testing

`moonbitstack/moondb/laws` verifies connection pool headroom (`pool_headroom`, `can_acquire`) and savepoint nesting depth (`savepoint_depth`) with `moon prove src/laws`. Inject `&@moondb.Driver` / `&@moondb.AsyncDriver` via `@moondi` and test against `MockDriver` with `@moontest`.
