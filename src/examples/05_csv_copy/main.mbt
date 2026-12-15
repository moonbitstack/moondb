// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn main {
  try {
    let cols = ["id", "name", "tag"]
    let rows : Array[@moondb.Row] = [
      {
        columns: cols,
        values: [
          @moondb.Value::Int(1),
          @moondb.Value::Text("Nova, \"the first\""),
          @moondb.Value::Null,
        ],
      },
      {
        columns: cols,
        values: [
          @moondb.Value::Int(2),
          @moondb.Value::Text("Iris"),
          @moondb.Value::Text("ready"),
        ],
      },
    ]

    // CSV round-trip
    let csv = @moondb.copy_encode_rows(cols, rows[:])
    let decoded = @moondb.copy_decode_rows(csv)
    println("csv rows: \{decoded.length()}, format: Csv")

    // TSV round-trip with \N NULL marker
    let tsv_opts = @moondb.CopyOptions::tsv()
    let tsv = @moondb.copy_encode_rows(cols, rows[:], options=tsv_opts)
    let tsv_rows = @moondb.copy_decode_rows(tsv, columns=cols, options=tsv_opts)
    println("tsv rows: \{tsv_rows.length()}, format: Tsv")

    // Streaming COPY decoder across chunk boundaries
    let dec = @moondb.CopyStreamDecoder::new()
    let c1 = dec.push(b"id,name\n1,\"Al")
    let c2 = dec.push(b"ice, Bob\"\n2,\"\"")
    let c3 = dec.finish()
    let total = c1.length() + c2.length() + c3.length()
    println("streamed rows: \{total}, cols: \{dec.columns().length()}")
  } catch {
    err => {
      let msg = err.to_string()
      println("error: \{msg}")
    }
  }
}
