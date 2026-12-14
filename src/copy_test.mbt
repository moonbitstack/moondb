// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "copy_encode_rows and copy_decode_rows roundtrip CSV with quotes and NULLs" {
  let cols = ["id", "note", "tag"]
  let rows : Array[@moondb.Row] = [
    {
      columns: cols,
      values: [
        @moondb.Value::Int(1),
        @moondb.Value::Text("hello, \"world\"\nline2"),
        @moondb.Value::Null,
      ],
    },
    {
      columns: cols,
      values: [
        @moondb.Value::Int64(42L),
        @moondb.Value::Bool(true),
        @moondb.Value::Text("ok"),
      ],
    },
  ]
  let csv = @moondb.copy_encode_rows(cols, rows[:])
  let decoded = @moondb.copy_decode_rows(csv)
  assert_eq(decoded.length(), 2)
  assert_eq(decoded[0].columns, cols)
  assert_eq(decoded[0].values, [
    @moondb.Value::Text("1"),
    @moondb.Value::Text("hello, \"world\"\nline2"),
    @moondb.Value::Null,
  ])
  assert_eq(decoded[1].values, [
    @moondb.Value::Text("42"),
    @moondb.Value::Text("true"),
    @moondb.Value::Text("ok"),
  ])
}

///|
test "copy_encode_rows and copy_decode_rows handle TSV and \\N null marker" {
  let cols = ["a", "b", "c"]
  let opts = @moondb.CopyOptions::tsv()
  let rows : Array[@moondb.Row] = [
    {
      columns: cols,
      values: [
        @moondb.Value::Blob(b"\xde\xad"),
        @moondb.Value::Null,
        @moondb.Value::Numeric("12.34"),
      ],
    },
  ]
  let tsv = @moondb.copy_encode_rows(cols, rows[:], options=opts)
  assert_eq(tsv, "dead\t\\N\t12.34\n")
  let decoded = @moondb.copy_decode_rows(tsv, columns=cols, options=opts)
  assert_eq(decoded.length(), 1)
  assert_eq(decoded[0].values, [
    @moondb.Value::Text("dead"),
    @moondb.Value::Null,
    @moondb.Value::Text("12.34"),
  ])
}

///|
test "CopyStreamDecoder handles chunk boundaries and finish() without trailing newline" {
  let dec = @moondb.CopyStreamDecoder::new()
  let r1 = dec.push(b"id,name\n1,\"Al")
  assert_eq(r1.length(), 0)
  assert_eq(dec.columns(), ["id", "name"])
  let r2 = dec.push(b"ice, Bob\"\n2,")
  assert_eq(r2.length(), 1)
  assert_eq(r2[0].values, [
    @moondb.Value::Text("1"),
    @moondb.Value::Text("Alice, Bob"),
  ])
  let r3 = dec.push(b"\"\"")
  assert_eq(r3.length(), 0)
  let r4 = dec.finish()
  assert_eq(r4.length(), 1)
  assert_eq(r4[0].values, [@moondb.Value::Text("2"), @moondb.Value::Null])
}

///|
test "copy helpers reject width mismatches and malformed CSV" {
  let bad_width = Some(
    @moondb.copy_encode_rows(["a", "b"], [
      { columns: ["a"], values: [@moondb.Value::Int(1)], },
    ]),
  ) catch {
    _ => None
  }
  assert_true(bad_width is None)

  let bad_csv = Some(@moondb.copy_decode_rows("a,b\n1,\"unterminated")) catch {
    _ => None
  }
  assert_true(bad_csv is None)
}
