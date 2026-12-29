// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// RowDescription / DataRow decoding and result-reading state machine.

///|
priv struct QueryOutcome {
  rows : Array[Row]
  command_tag : String
}

///|
priv struct ResultPlan {
  names : Array[String]
  oids : Array[Int32]
  formats : Array[Int32]
}

///|
fn ResultPlan::empty() -> ResultPlan {
  { names: [], oids: [], formats: [], }
}

///|
fn ResultPlan::chosen(desc : ResultPlan, vector_oid~ : Int32 = 0) -> ResultPlan {
  {
    names: desc.names,
    oids: desc.oids,
    formats: desc.oids.map(fn(oid) {
      if uses_binary(oid, vector_oid~) {
        1
      } else {
        0
      }
    }),
  }
}

///|
async fn PgConn::read_results(
  self : PgConn,
  plan : ResultPlan?,
) -> QueryOutcome raise DbError {
  let rows : Array[Row] = []
  let mut described = match plan {
    Some(p) => p
    None => ResultPlan::empty()
  }
  let mut command_tag = ""
  for ;; {
    let (tag, payload) = self.read_message()
    match tag {
      84 => {
        let parsed = Ok(parse_row_description(payload)) catch { e => Err(e) }
        match parsed {
          Ok(info) => {
            let (names, oids) = info
            described = { names, oids, formats: described.formats, }
          }
          Err(e) => {
            self.drain_until_ready()
            raise e
          }
        }
      }
      68 => {
        let parsed = Ok(
          parse_data_row(
            payload,
            described.names,
            described.oids,
            formats=described.formats,
            vector_oid=self.vector_oid,
          ),
        ) catch {
          e => Err(e)
        }
        match parsed {
          Ok(row) => rows.push(row)
          Err(e) => {
            self.drain_until_ready()
            raise e
          }
        }
      }
      67 => {
        let r = ByteReader::new(payload)
        command_tag = r.cstring()
      }
      69 => {
        let detail = parse_error_detail(payload)
        self.drain_until_ready()
        raise @moondb.DbError::Server(detail)
      }
      90 => return QueryOutcome::{ rows, command_tag, }
      71 | 72 =>
        raise @moondb.DbError::QueryError(
          "protocol: COPY must be invoked via copy_in_stream/copy_out_stream/bulk_ingest",
        )
      83 => {
        let r = ByteReader::new(payload)
        self.params.set(r.cstring(), r.cstring())
      }
      _ => ()
    }
  }
}

///|
async fn PgConn::read_describe(self : PgConn) -> ResultPlan raise DbError {
  let mut plan = ResultPlan::empty()
  for ;; {
    let (tag, payload) = self.read_message()
    match tag {
      84 => {
        let parsed = Ok(parse_row_description(payload)) catch { e => Err(e) }
        match parsed {
          Ok(info) => {
            let (names, oids) = info
            plan = ResultPlan::{ names, oids, formats: [], }
          }
          Err(e) => {
            self.drain_until_ready()
            raise e
          }
        }
      }
      69 => {
        let detail = parse_error_detail(payload)
        self.drain_until_ready()
        raise @moondb.DbError::Server(detail)
      }
      90 => return plan
      _ => ()
    }
  }
}

///|
fn parse_row_description(
  payload : Bytes,
) -> (Array[String], Array[Int32]) raise DbError {
  let r = ByteReader::new(payload)
  let count = r.i16()
  let names : Array[String] = []
  let oids : Array[Int32] = []
  for _i in 0..<count {
    names.push(r.cstring())
    r.i32() |> ignore
    r.i16() |> ignore
    oids.push(r.i32())
    r.i16() |> ignore
    r.i32() |> ignore
    r.i16() |> ignore
  }
  (names, oids)
}

///|
fn parse_data_row(
  payload : Bytes,
  col_names : Array[String],
  col_oids : Array[Int32],
  formats~ : Array[Int32] = [],
  vector_oid~ : Int32 = 0,
) -> Row raise DbError {
  let r = ByteReader::new(payload)
  let count = r.i16()
  let values : Array[Value] = []
  for i in 0..<count {
    let cell_len = r.i32()
    if cell_len < 0 {
      values.push(@moondb.Value::Null)
    } else {
      let oid = if i < col_oids.length() { col_oids[i] } else { 0 }
      let binary = i < formats.length() && formats[i] == 1
      if binary {
        values.push(decode_binary(oid, r.take(cell_len), vector_oid~))
      } else {
        values.push(
          decode_value(oid, false, utf8_decode(r.take(cell_len)), vector_oid~),
        )
      }
    }
  }
  @moondb.Row::{ columns: col_names, values, }
}
