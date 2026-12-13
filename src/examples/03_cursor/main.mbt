///|
fn main {
  let cur = @moondb.ArrayCursor::new([])
  let rows = try! @moondb.drain(cur)
  cur.close()
  println("moondb 03_cursor: drained \{rows.length()} rows")
}
