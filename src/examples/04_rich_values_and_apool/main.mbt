///|
priv struct InMemAsyncDriver {
  mut closed : Bool
}

///|
impl @moondb.AsyncDriver for InMemAsyncDriver with fn execute(
  _self,
  _sql,
  _params,
) {
  { rows_affected: 1L, last_insert_id: 1L, }
}

///|
impl @moondb.AsyncDriver for InMemAsyncDriver with fn query(
  _self,
  _sql,
  _params,
) {
  []
}

///|
impl @moondb.AsyncDriver for InMemAsyncDriver with fn begin(_self) {
  ()
}

///|
impl @moondb.AsyncDriver for InMemAsyncDriver with fn commit(_self) {
  ()
}

///|
impl @moondb.AsyncDriver for InMemAsyncDriver with fn rollback(_self) {
  ()
}

///|
impl @moondb.AsyncDriver for InMemAsyncDriver with fn close(self) {
  self.closed = true
}

///|
impl @moondb.AsyncDriver for InMemAsyncDriver with fn ping(self) {
  !self.closed
}

///|
async fn main {
  // 1. Built-in and custom DialectSpec
  let custom_dialect = @moondb.DialectSpec::custom(
    "snowflake-like",
    placeholder_style=@moondb.PlaceholderStyle::Dollar,
    supports_returning=true,
    supports_upsert=true,
  )
  let quoted = custom_dialect.quote_ident("order_items")

  // 2. First-class typed Value roundtrips (Date, Dec, Uuid)
  let d = try! @moondate.Date::new(2026, 12, 14)
  let dv : @moondb.Value = @moondb.ToValue::to_value(d)
  let d_back : @moondate.Date = try! @moondb.FromValue::from_value(dv)

  let dec_val = try! @dec.Dec::parse("123.45")
  let dv_dec : @moondb.Value = @moondb.ToValue::to_value(dec_val)
  let dec_back : @dec.Dec = try! @moondb.FromValue::from_value(dv_dec)

  let uid = try! @moonuuid.Uuid::of_bytes(
    b"\x55\x0e\x84\x00\xe2\x9b\x41\xd4\xa7\x16\x44\x66\x55\x44\x00\x00",
  )
  let dv_uid : @moondb.Value = @moondb.ToValue::to_value(uid)
  let uid_back : @moonuuid.Uuid = try! @moondb.FromValue::from_value(dv_uid)

  // 3. AsyncPool over AsyncDriver
  let pool : @apool.AsyncPool[InMemAsyncDriver] = try! @apool.AsyncPool::new(
    () => { closed: false, },
    max_size=4,
  )
  let open_before = pool.open_count()
  let ping_ok = try! pool.with_conn(conn => {
    ignore(@moondb.AsyncDriver::query(conn, "SELECT 1", []))
    !conn.closed
  })
  pool.close_all()
  println(
    "moondb 04_rich_values_and_apool: quoted=\{quoted} date=\{d == d_back} dec=\{dec_val == dec_back} uuid=\{uid == uid_back} pool_ping=\{ping_ok} open_before=\{open_before}",
  )
}
