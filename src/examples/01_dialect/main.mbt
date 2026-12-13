///|
fn main {
  let pg = @moondb.Dialect::Postgres
  let named = try! @moondb.rewrite_named(
    "SELECT * FROM users WHERE id = :id AND active = :active", pg,
  )
  println("moondb 01_dialect: \{pg.name()} -> \{named.sql}")
}
