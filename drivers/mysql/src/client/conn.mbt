// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A live MySQL connection over a raw TCP socket, speaking the wire protocol in
/// pure MoonBit. Owns the socket for its whole lifetime, so `begin`/`commit`/
/// `rollback` bracket a real server-side transaction and a bounded LRU
/// `StmtCache` reuses server-side prepared statements.
pub struct MysqlConn {
  stream : @tcp.Conn
  mut seq : Int32
  mut closed : Bool
  server_kind : @moonmysql.ServerKind
  mut streaming : Bool
  mut quote_mode : @moonmysql.QuoteMode
  stmt_cache : @moondb.StmtCache[Int32]
}

///|
/// The dialect (MySQL or MariaDB) reported by the server's handshake.
pub fn MysqlConn::server_kind(self : MysqlConn) -> @moonmysql.ServerKind {
  self.server_kind
}

///|
/// Read one logical packet payload from a stream, reassembling
/// `0xFFFFFF`-length continuation frames.
async fn read_packet_stream(r : &@io.Reader) -> (Bytes, Int32) {
  let out = Buffer()
  let mut seq = 0
  for ;; {
    let hdr = r.read_exactly(4)
    let len = hdr[0].to_int() | (hdr[1].to_int() << 8) | (hdr[2].to_int() << 16)
    seq = hdr[3].to_int()
    if len > 0 {
      out.write_bytesview(r.read_exactly(len)[:])
    }
    if len < 0xFFFFFF {
      break
    }
  }
  (out.to_bytes(), seq)
}

///|
async fn MysqlConn::read_packet(self : MysqlConn) -> Bytes {
  let (payload, seq) = read_packet_stream((self.stream : &@io.Reader))
  self.seq = seq
  payload
}

///|
/// Write one packet, splitting payloads of `0xFFFFFF` bytes or more across
/// continuation frames (with a trailing empty frame on exact multiples).
async fn write_packet_stream(
  w : &@io.Writer,
  seq : Int32,
  payload : Bytes,
) -> Unit {
  let limit = 0xFFFFFF
  if payload.length() >= limit {
    let mut off = 0
    let mut s = seq
    while off < payload.length() {
      let end = if off + limit < payload.length() {
        off + limit
      } else {
        payload.length()
      }
      write_one_packet_stream(w, s, payload[off:end].to_owned())
      s = (s + 1) & 0xFF
      off = end
    }
    if payload.length() % limit == 0 {
      write_one_packet_stream(w, s, b"")
    }
    return
  }
  write_one_packet_stream(w, seq, payload)
}

///|
async fn write_one_packet_stream(
  w : &@io.Writer,
  seq : Int32,
  payload : Bytes,
) -> Unit {
  let buf = Buffer()
  let n = payload.length()
  buf.write_byte((n & 0xFF).to_byte())
  buf.write_byte(((n >> 8) & 0xFF).to_byte())
  buf.write_byte(((n >> 16) & 0xFF).to_byte())
  buf.write_byte((seq & 0xFF).to_byte())
  buf.write_bytesview(payload[:])
  w.write(buf.to_bytes())
}

///|
async fn MysqlConn::write_packet(
  self : MysqlConn,
  seq : Int32,
  payload : Bytes,
) -> Unit {
  write_packet_stream((self.stream : &@io.Writer), seq, payload)
}

///|
/// Open a connection to `host:port` and complete the auth handshake against
/// `user`/`password`, selecting `database` (empty for none).
pub async fn MysqlConn::connect(
  host : String,
  port : Int32,
  user : String,
  password : String,
  database : String,
  tls? : @tls.Client,
  charset~ : Int32 = 45,
  stmt_cache_capacity~ : Int32 = 64,
) -> MysqlConn {
  let addr = @socket.Addr::resolve(host, port~)
  let tcp = @socket.Tcp::connect(addr)
  let (greeting, greeting_seq) = read_packet_stream((tcp : &@io.Reader))
  let handshake = @moonmysql.parse_handshake(greeting)
  let use_tls = tls is Some(_)
  if use_tls && (handshake.capability & @moonmysql.client_ssl) == 0 {
    tcp.close()
    raise @moonmysql.UnsupportedError("server does not offer CLIENT_SSL")
  }
  let stream = if use_tls {
    write_packet_stream(
      (tcp : &@io.Writer),
      greeting_seq + 1,
      @moonmysql.build_ssl_request(database, charset~),
    )
    let client = match tls {
      Some(c) => c
      None => abort("tls is Some")
    }
    @tcp.Conn::client(tcp, client, host) catch {
      e => {
        tcp.close()
        raise @moonmysql.ProtocolError(
          "TLS handshake with " + host + ": " + e.to_string(),
        )
      }
    }
  } else {
    @tcp.Conn::plain(tcp)
  }
  let conn = MysqlConn::{
    stream,
    seq: if use_tls {
      greeting_seq + 1
    } else {
      greeting_seq
    },
    closed: false,
    server_kind: handshake.server_kind,
    streaming: false,
    quote_mode: @moonmysql.QuoteMode::Backslash,
    stmt_cache: @moondb.StmtCache::new(capacity=stmt_cache_capacity),
  }
  let pw = @utf8.encode(password[:])
  errdefer conn.stream.close()
  conn.send_handshake_response(
    handshake,
    user,
    pw,
    database,
    ssl=use_tls,
    charset~,
  )
  conn.finish_auth(handshake, pw, use_tls)
  conn.learn_quoting()
  conn
}

///|
priv enum Outcome {
  Exec(@moonmysql.OkPacket)
  Rows(Array[@moonmysql.ColumnDef], Array[Bytes])
}

///|
/// Send a `COM_QUERY` carrying `query_bytes` and consume every result set.
async fn MysqlConn::command_all(
  self : MysqlConn,
  query_bytes : Bytes,
) -> Array[Outcome] {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moonmysql.ProtocolError(
      "a query stream is still open on this connection; drain it or call close() before the next command",
    )
  }
  let payload = Buffer()
  payload.write_byte(b'\x03') // COM_QUERY
  payload.write_bytesview(query_bytes[:])
  self.write_packet(0, payload.to_bytes())
  let outcomes : Array[Outcome] = []
  let mut more = true
  while more {
    let first = self.read_packet()
    if @moonmysql.is_err_packet(first) {
      raise @moonmysql.parse_err(first)
    }
    if @moonmysql.is_ok_packet(first) {
      let ok = @moonmysql.parse_ok(first)
      more = (ok.status & @moonmysql.server_more_results_exists) != 0
      outcomes.push(Exec(ok))
      continue
    }
    if first.length() > 0 && first[0].to_int() == 0xFB {
      raise @moonmysql.UnsupportedError("LOCAL INFILE is not supported")
    }
    let reader = @moonmysql.PacketReader::new(first)
    let column_count = reader.lenenc_uint().to_int()
    let columns : Array[@moonmysql.ColumnDef] = []
    for _ in 0..<column_count {
      columns.push(@moonmysql.parse_column_def(self.read_packet()))
    }
    let after_columns = self.read_packet()
    if @moonmysql.is_err_packet(after_columns) {
      raise @moonmysql.parse_err(after_columns)
    }
    let rows : Array[Bytes] = []
    if !@moonmysql.is_eof_packet(after_columns) {
      rows.push(after_columns)
    }
    let mut terminator = after_columns
    for ;; {
      let p = self.read_packet()
      if @moonmysql.is_err_packet(p) {
        raise @moonmysql.parse_err(p)
      }
      if @moonmysql.is_eof_packet(p) {
        terminator = p
        break
      }
      rows.push(p)
    }
    more = @moonmysql.has_more_results(terminator)
    outcomes.push(Rows(columns, rows))
  }
  outcomes
}

///|
/// Run a statement that answers with more than one result set.
pub async fn MysqlConn::query_multi(
  self : MysqlConn,
  sql : String,
  params : Array[@moondb.Value],
) -> Array[Array[@moondb.Row]] {
  if params.length() > 0 {
    raise @moonmysql.UnsupportedError(
      "multiple result sets are only read on the text protocol; pass no parameters",
    )
  }
  let outcomes = self.command_all(
    @moonmysql.bind_params(sql, params, mode=self.quote_mode),
  )
  let sets : Array[Array[@moondb.Row]] = []
  for outcome in outcomes {
    match outcome {
      Exec(_) => sets.push([])
      Rows(columns, row_payloads) =>
        sets.push(@moonmysql.build_text_rows(columns, row_payloads))
    }
  }
  sets
}

///|
async fn MysqlConn::command(self : MysqlConn, query_bytes : Bytes) -> Outcome {
  let outcomes = self.command_all(query_bytes)
  match outcomes[0] {
    Exec(ok) => Exec(ok)
    Rows(columns, rows) => Rows(columns, rows)
  }
}

///|
/// Run a non-row statement and report the rows affected and last insert id.
pub async fn MysqlConn::execute(
  self : MysqlConn,
  sql : String,
  params : Array[@moondb.Value],
) -> @moondb.ExecResult {
  if params.length() > 0 {
    return self.prepared_execute(sql, params)
  }
  match
    self.command(@moonmysql.bind_params(sql, params, mode=self.quote_mode)) {
    Exec(ok) =>
      @moondb.ExecResult::{
        rows_affected: ok.affected_rows,
        last_insert_id: ok.last_insert_id,
      }
    Rows(_, _) =>
      raise @moonmysql.ProtocolError(
        "execute() was given a row-returning statement; use query()",
      )
  }
}

///|
/// Run a row-returning statement and materialise every [`@moondb.Row`].
pub async fn MysqlConn::query(
  self : MysqlConn,
  sql : String,
  params : Array[@moondb.Value],
) -> Array[@moondb.Row] {
  if params.length() > 0 {
    return self.prepared_query(sql, params)
  }
  match
    self.command(@moonmysql.bind_params(sql, params, mode=self.quote_mode)) {
    Rows(columns, row_payloads) =>
      @moonmysql.build_text_rows(columns, row_payloads)
    Exec(_) => []
  }
}

///|
/// Begin a server-side transaction.
pub async fn MysqlConn::begin(self : MysqlConn) -> Unit {
  let _ = self.command(b"START TRANSACTION")
}

///|
/// Begin a server-side transaction with explicit isolation level and access mode.
pub async fn MysqlConn::begin_with(
  self : MysqlConn,
  opts : @moondb.TxOptions,
) -> Unit {
  match opts.isolation {
    Some(iso) => {
      let level = match iso {
        @moondb.IsolationLevel::ReadUncommitted => "READ UNCOMMITTED"
        @moondb.IsolationLevel::ReadCommitted => "READ COMMITTED"
        @moondb.IsolationLevel::RepeatableRead => "REPEATABLE READ"
        @moondb.IsolationLevel::Serializable => "SERIALIZABLE"
        @moondb.IsolationLevel::Snapshot => "REPEATABLE READ"
      }
      let _ = self.command(
        @utf8.encode("SET TRANSACTION ISOLATION LEVEL " + level),
      )
    }
    None => ()
  }
  match opts.access {
    @moondb.AccessMode::ReadOnly => {
      let _ = self.command(b"START TRANSACTION READ ONLY")
    }
    @moondb.AccessMode::ReadWrite => {
      let _ = self.command(b"START TRANSACTION READ WRITE")
    }
  }
}

///|
/// Commit the current transaction.
pub async fn MysqlConn::commit(self : MysqlConn) -> Unit {
  let _ = self.command(b"COMMIT")
}

///|
/// Roll back the current transaction.
pub async fn MysqlConn::rollback(self : MysqlConn) -> Unit {
  let _ = self.command(b"ROLLBACK")
}

///|
/// Reset session state via `COM_RESET_CONNECTION` (`0x1F`) and clear the cached
/// prepared statement handles (the server discards them on reset).
pub async fn MysqlConn::reset_connection(self : MysqlConn) -> Unit {
  if self.closed {
    raise @moondb.DbError::Closed
  }
  if self.streaming {
    raise @moonmysql.ProtocolError(
      "a query stream is still open on this connection; drain it or call close() before reset",
    )
  }
  self.write_packet(0, @moonmysql.build_reset_connection())
  expect_ok_or_err(self.read_packet())
  self.stmt_cache.clear() |> ignore
}

///|
/// Close the socket (best-effort, idempotent).
pub fn MysqlConn::close(self : MysqlConn) -> Unit {
  if !self.closed {
    self.closed = true
    self.stmt_cache.clear() |> ignore
    self.stream.close()
  }
}
