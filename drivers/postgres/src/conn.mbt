// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The async PostgreSQL connection — the driver itself.

///|
/// A live connection to a PostgreSQL backend, already past the startup
/// handshake and sitting at `ReadyForQuery`.
pub struct PgConn {
  stream : PgWire
  host : String
  port : Int32
  mut closed : Bool
  mut streaming : Bool
  params : Map[String, String]
  mut pid : Int32
  mut secret : Int32
  // Bounded LRU cache mapping SQL text → server-side prepared statement name.
  statements : @moondb.StmtCache[String]
  // SQL → (column names, type OIDs) cached from the first binary Describe.
  described : Map[String, (Array[String], Array[Int32])]
  mut next_stmt : Int32
  // Dynamically discovered `pgvector` OID (0 if unknown / not registered).
  mut vector_oid : Int32
}

///|
/// Open a connection and complete the startup handshake.
pub async fn PgConn::connect(
  host : String,
  port : Int32,
  user : String,
  password : String,
  database : String,
  tls? : @tls.Client,
  stmt_cache_capacity~ : Int32 = 64,
) -> PgConn raise DbError {
  let addr = @socket.Addr::resolve(host, port~) catch {
    e => raise @moondb.DbError::ConnectError("resolve \{host}: \{e}")
  }
  let tcp = @socket.Tcp::connect(addr) catch {
    e => raise @moondb.DbError::ConnectError("connect \{host}:\{port}: \{e}")
  }
  let stream = match tls {
    None => @tcp.Conn::plain(tcp)
    Some(client) => {
      (tcp : &@io.Writer).write(build_ssl_request()) catch {
        e => {
          tcp.close()
          raise @moondb.DbError::ConnectError("write SSLRequest: \{e}")
        }
      }
      let answer = (tcp : &@io.Reader).read_exactly(1) catch {
        e => {
          tcp.close()
          raise @moondb.DbError::ConnectError("read SSL answer: \{e}")
        }
      }
      if answer.length() != 1 || answer[0].to_int() != 83 {
        tcp.close()
        raise @moondb.DbError::ConnectError("server refused TLS (answered N)")
      }
      @tcp.Conn::client(tcp, client, host) catch {
        e => {
          tcp.close()
          raise @moondb.DbError::ConnectError(
            "TLS handshake with \{host}: \{e}",
          )
        }
      }
    }
  }
  let channel = if tls is Some(_) {
    let peer = stream.peer()
    if peer.length() > 0 {
      Some(@sha2.hash(peer[0][:]))
    } else {
      None
    }
  } else {
    None
  }
  let conn = PgConn::{
    stream: PgWire::tcp(stream),
    host,
    port,
    closed: false,
    streaming: false,
    params: Map([]),
    pid: 0,
    secret: 0,
    statements: @moondb.StmtCache::new(capacity=stmt_cache_capacity),
    described: Map([]),
    next_stmt: 0,
    vector_oid: 0,
  }
  errdefer conn.stream.close()
  conn.write_all(build_startup(user, database))
  conn.run_startup(user, password, channel)
  conn
}

///|
async fn PgConn::write_all(self : PgConn, bytes : Bytes) -> Unit raise DbError {
  self.stream.write(bytes) catch {
    e => raise @moondb.DbError::ConnectError("write: \{e}")
  }
}

///|
/// Read one framed backend message: 1-byte tag, Int32 self-inclusive length, payload.
async fn PgConn::read_message(self : PgConn) -> (Int32, Bytes) raise DbError {
  let head = self.stream.read_exactly(5) catch {
    e => raise @moondb.DbError::ConnectError("read header: \{e}")
  }
  if head.length() < 5 {
    raise @moondb.DbError::ConnectError("connection closed mid-message")
  }
  let tag = head[0].to_int()
  guard @fixed.read_i32(head[:], at=1) is Some(len) else {
    raise @moondb.DbError::QueryError("protocol: truncated message header")
  }
  let body_len = len - 4
  if body_len < 0 {
    raise @moondb.DbError::QueryError("protocol: negative message length")
  }
  let payload = if body_len == 0 {
    b""
  } else {
    self.stream.read_exactly(body_len) catch {
      e => raise @moondb.DbError::ConnectError("read body: \{e}")
    }
  }
  (tag, payload)
}

///|
async fn PgConn::drain_until_ready(self : PgConn) -> Unit raise DbError {
  for ;; {
    let (tag, _payload) = self.read_message()
    if tag == 90 {
      return
    }
  }
}

///|
/// Run a row-returning statement and materialise every row.
pub async fn PgConn::query(
  self : PgConn,
  sql : String,
  params : Array[Value],
  binary~ : Bool = false,
) -> Array[Row] raise DbError {
  self.run_statement(sql, params, binary~).rows
}

///|
/// Run a non-row statement (INSERT/UPDATE/DELETE/DDL) and report rows changed.
pub async fn PgConn::execute(
  self : PgConn,
  sql : String,
  params : Array[Value],
) -> ExecResult raise DbError {
  let outcome = self.run_statement(sql, params)
  @moondb.ExecResult::{
    rows_affected: command_tag_rows(outcome.command_tag),
    last_insert_id: 0,
  }
}

///|
async fn PgConn::send_statement(
  self : PgConn,
  sql : String,
  params : Array[Value],
  binary~ : Bool = false,
) -> ResultPlan? raise DbError {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moondb.DbError::QueryError(
      "a query stream is still open on this connection; drain it or call close() before the next statement",
    )
  }
  if params.length() == 0 && !binary {
    self.write_all(build_query(sql))
    return None
  }
  let translated = translate_placeholders(sql)
  let (name, fresh, evicted) = self.statement_for(sql, translated)
  let mut batch = match evicted {
    Some(old) => build_close_statement_msg(old)
    None => b""
  }
  if fresh {
    batch = concat_bytes(batch, build_parse_named(name, translated))
  }
  if binary {
    match self.described.get(sql) {
      Some(cached) => {
        let (names, oids) = cached
        let described = ResultPlan::{ names, oids, formats: [], }.chosen(
          vector_oid=self.vector_oid,
        )
        batch = concat_bytes(
          batch,
          build_bind_named("", name, params, formats=described.formats),
        )
        batch = concat_bytes(batch, build_execute())
        batch = concat_bytes(batch, build_sync())
        self.write_all(batch)
        return Some(described)
      }
      None => {
        batch = concat_bytes(batch, build_describe_statement(name))
        batch = concat_bytes(batch, build_sync())
        self.write_all(batch)
        let described = self.read_describe().chosen(vector_oid=self.vector_oid)
        self.described.set(sql, (described.names, described.oids))
        let mut bind = build_bind_named(
          "",
          name,
          params,
          formats=described.formats,
        )
        bind = concat_bytes(bind, build_execute())
        bind = concat_bytes(bind, build_sync())
        self.write_all(bind)
        return Some(described)
      }
    }
  }
  batch = concat_bytes(batch, build_bind_named("", name, params))
  batch = concat_bytes(batch, build_describe_portal())
  batch = concat_bytes(batch, build_execute())
  batch = concat_bytes(batch, build_sync())
  self.write_all(batch)
  None
}

///|
/// Register or reuse a bounded-LRU cached prepared statement for `sql`.
/// Returns `(name, is_fresh, evicted_name)`.
fn PgConn::statement_for(
  self : PgConn,
  sql : String,
  _translated : String,
) -> (String, Bool, String?) {
  match self.statements.get(sql) {
    Some(name) => (name, false, None)
    None => {
      self.next_stmt += 1
      let name = "s" + self.next_stmt.to_string()
      let evicted = self.statements.put(sql, name)
      match evicted {
        Some(_) => self.described.remove(sql) |> ignore
        None => ()
      }
      (name, true, evicted)
    }
  }
}

///|
async fn PgConn::run_statement(
  self : PgConn,
  sql : String,
  params : Array[Value],
  binary~ : Bool = false,
) -> QueryOutcome raise DbError {
  let plan = self.send_statement(sql, params, binary~)
  self.read_results(plan)
}

///|
pub async fn PgConn::begin(self : PgConn) -> Unit raise DbError {
  self.run_statement("BEGIN", []) |> ignore
}

///|
pub async fn PgConn::begin_with(
  self : PgConn,
  opts : @moondb.TxOptions,
) -> Unit raise DbError {
  self.run_statement(format_begin_sql(opts), []) |> ignore
}

///|
pub async fn PgConn::commit(self : PgConn) -> Unit raise DbError {
  self.run_statement("COMMIT", []) |> ignore
}

///|
pub async fn PgConn::rollback(self : PgConn) -> Unit raise DbError {
  self.run_statement("ROLLBACK", []) |> ignore
}

///|
pub async fn PgConn::close(self : PgConn) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  @async.protect_from_cancel(() => {
    self.stream.write(build_terminate()) catch {
      _ => ()
    }
  })
  self.stream.close()
}

///|
pub fn PgConn::parameter(self : PgConn, name : String) -> String? {
  self.params.get(name)
}

///|
pub fn PgConn::backend_pid(self : PgConn) -> Int32 {
  self.pid
}

///|
pub fn PgConn::is_closed(self : PgConn) -> Bool {
  self.closed
}

///|
pub fn PgConn::is_streaming(self : PgConn) -> Bool {
  self.streaming
}

///|
/// Cancel the query currently running on this connection via a separate socket.
pub async fn PgConn::cancel(self : PgConn) -> Unit raise DbError {
  let addr = @socket.Addr::resolve(self.host, port=self.port) catch {
    e => raise @moondb.DbError::ConnectError("resolve \{self.host}: \{e}")
  }
  let tcp = @socket.Tcp::connect(addr) catch {
    e => raise @moondb.DbError::ConnectError("cancel connect: \{e}")
  }
  (tcp : &@io.Writer).write(build_cancel_request(self.pid, self.secret)) catch {
    e => {
      tcp.close()
      raise @moondb.DbError::ConnectError("cancel write: \{e}")
    }
  }
  tcp.close()
}

///|
pub extend PgConn with @moondb.AsyncDriver::{ping}
