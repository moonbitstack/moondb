// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "PgConn::spec exposes postgres_spec capabilities" {
  let (conn, _peer) = scripted()
  let drv : &@moondb.AsyncDriver = conn
  let spec = drv.spec()
  assert_eq(spec.name, "postgres")
  assert_eq(spec.placeholder_style == @moondb.PlaceholderStyle::Dollar, true)
  assert_eq(spec.supports_returning, true)
  assert_eq(spec.supports_vector, true)
  assert_eq(spec.supports_pipeline, true)
}

///|
test "format_begin_sql renders isolation, access mode, and deferrable" {
  assert_eq(format_begin_sql(@moondb.TxOptions::default()), "BEGIN READ WRITE")
  assert_eq(format_begin_sql(@moondb.TxOptions::read_only()), "BEGIN READ ONLY")
  assert_eq(
    format_begin_sql(
      @moondb.TxOptions::serializable(access=@moondb.AccessMode::ReadOnly),
    ),
    "BEGIN ISOLATION LEVEL SERIALIZABLE READ ONLY",
  )
  assert_eq(
    format_begin_sql(@moondb.TxOptions::snapshot()),
    "BEGIN ISOLATION LEVEL REPEATABLE READ READ WRITE",
  )
  assert_eq(
    format_begin_sql(@moondb.TxOptions::{
      isolation: Some(@moondb.IsolationLevel::Serializable),
      access: @moondb.AccessMode::ReadOnly,
      deferrable: true,
    }),
    "BEGIN ISOLATION LEVEL SERIALIZABLE READ ONLY DEFERRABLE",
  )
}

///|
test "pgvector text and binary codecs round-trip and reject malformed inputs" {
  let vec : FixedArray[Float] = [1.0, -2.5, 0.25]
  let text = encode_vector_text(vec)
  assert_eq(text, "[1,-2.5,0.25]")
  assert_eq(decode_vector_text(text) == Some(vec), true)
  assert_eq(decode_vector_text("[]") == Some([]), true)
  assert_eq(decode_vector_text("not-a-vec") is None, true)
  let bin = encode_vector_binary(vec)
  assert_eq(bin.length(), 4 + 3 * 4)
  let decoded = decode_vector_binary(bin)
  assert_eq(decoded == vec, true)
  let bad_hdr = try {
    decode_vector_binary(b"\x00\x01") |> ignore
    false
  } catch {
    _ => true
  }
  assert_eq(bad_hdr, true)
  let bad_flag = try {
    decode_vector_binary(b"\x00\x00\x00\x01") |> ignore
    false
  } catch {
    _ => true
  }
  assert_eq(bad_flag, true)
}

///|
test "encode_param and decode_value handle Float and Vector" {
  match encode_param(@moondb.Value::Float(1.5)) {
    Some(b) => assert_eq(utf8_decode(b), "1.5")
    None => fail("Float became NULL")
  }
  let vec : FixedArray[Float] = [0.5, 1.5]
  match encode_param(@moondb.Value::Vector(vec)) {
    Some(b) => assert_eq(utf8_decode(b), "[0.5,1.5]")
    None => fail("Vector became NULL")
  }
  let oid = 16385
  assert_eq(
    decode_value(oid, false, "[0.5,1.5]", vector_oid=oid) ==
    @moondb.Value::Vector(vec),
    true,
  )
  assert_eq(uses_binary(oid, vector_oid=oid), true)
  let bin = encode_vector_binary(vec)
  assert_eq(
    decode_binary(oid, bin, vector_oid=oid) == @moondb.Value::Vector(vec),
    true,
  )
}

///|
test "pgcopy binary header, trailer, and row encoding" {
  assert_eq(pgcopy_header().length(), 19)
  assert_eq(pgcopy_trailer(), b"\xff\xff")
  let row = encode_pgcopy_row([
    @moondb.Value::Null,
    @moondb.Value::Int(7),
    @moondb.Value::Bool(true),
    @moondb.Value::Text("hi"),
    @moondb.Value::Vector([1.0, 2.0]),
  ])
  assert_eq(@fixed.read_i16(row[:], at=0), Some(5))
  assert_eq(@fixed.read_i32(row[:], at=2), Some(-1))
}

///|
async test "offline: bounded StmtCache evicts oldest prepared statement" {
  let (to_client, from_server) = @io.pipe()
  let (to_server, from_client) = @io.pipe()
  let conn : PgConn = {
    stream: PgWire::pipe(to_client, from_client),
    host: "scripted",
    port: 0,
    closed: false,
    streaming: false,
    params: Map([]),
    pid: 1,
    secret: 2,
    statements: @moondb.StmtCache::new(capacity=1),
    described: Map([]),
    next_stmt: 0,
    vector_oid: 0,
  }
  let peer : Peer = { out: from_server, inp: to_server, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      // Query 1: Parse s1, Bind, Describe, Execute, Sync
      assert_eq(peer.request().0, 80) // P
      assert_eq(peer.request().0, 66) // B
      assert_eq(peer.request().0, 68) // D
      assert_eq(peer.request().0, 69) // E
      assert_eq(peer.request().0, 83) // S
      peer.send(srv_parse_complete())
      peer.send(srv_bind_complete())
      peer.send(srv_command("SELECT 0"))
      peer.send(srv_ready())
      // Query 2 (capacity=1): Close s1, Parse s2, Bind, Describe, Execute, Sync
      let (close_tag, close_body) = peer.request()
      assert_eq(close_tag, 67) // C
      assert_eq(@utf8.decode(close_body), "Ss1\u{0}")
      assert_eq(peer.request().0, 80) // P (s2)
      assert_eq(peer.request().0, 66) // B
      assert_eq(peer.request().0, 68) // D
      assert_eq(peer.request().0, 69) // E
      assert_eq(peer.request().0, 83) // S
      peer.send(s_bytes(0x33)) // CloseComplete
      peer.send(srv_parse_complete())
      peer.send(srv_bind_complete())
      peer.send(srv_command("SELECT 0"))
      peer.send(srv_ready())
    })
    conn.query("SELECT $1", [@moondb.Value::Int(1)]) |> ignore
    assert_eq(conn.statements.len(), 1)
    conn.query("SELECT $1 + 1", [@moondb.Value::Int(2)]) |> ignore
    assert_eq(conn.statements.len(), 1)
    assert_eq(conn.statements.evictions(), 1L)
  })
}

///|
async test "offline: bulk_ingest streams PGCOPY header, rows, and trailer" {
  let (conn, peer) = scripted()
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let (q_tag, q_body) = peer.request()
      assert_eq(q_tag, 81) // 'Q'
      assert_eq(
        @utf8.decode(q_body),
        "COPY \"items\" (\"id\", \"val\") FROM STDIN (FORMAT binary)\u{0}",
      )
      // CopyInResponse ('G')
      peer.send(frame(b'G', b"\x01\x00\x02\x00\x01\x00\x01"))
      let (h_tag, h_body) = peer.request()
      assert_eq(h_tag, 100) // 'd'
      assert_eq(h_body, pgcopy_header())
      let (r1_tag, _) = peer.request()
      assert_eq(r1_tag, 100)
      let (r2_tag, _) = peer.request()
      assert_eq(r2_tag, 100)
      let (t_tag, t_body) = peer.request()
      assert_eq(t_tag, 100)
      assert_eq(t_body, pgcopy_trailer())
      let (done_tag, _) = peer.request()
      assert_eq(done_tag, 99) // 'c'
      peer.send(srv_command("COPY 2"))
      peer.send(srv_ready())
    })
    let sink = conn.bulk_ingest("items", columns=["id", "val"])
    let iface : &@moondb.AsyncBulkIngest = sink
    iface.write_row([@moondb.Value::Int(1), @moondb.Value::Text("a")])
    iface.write_row([@moondb.Value::Int(2), @moondb.Value::Text("b")])
    let res = iface.finish()
    assert_eq(res.rows_affected, 2L)
  })
}
