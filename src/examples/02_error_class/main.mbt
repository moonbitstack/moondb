///|
fn main {
  let kind = @moondb.classify_sqlstate("23505")
  let caps = @moondb.Capabilities::for_dialect(@moondb.Dialect::Sqlite)
  ignore(kind)
  println(
    "moondb 02_error_class: 23505 classified, sqlite caps=\{caps.count()}",
  )
}
