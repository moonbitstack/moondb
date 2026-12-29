// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "db error renders a one-line message per case" {
  assert_eq(
    (ConnectError("refused") : @moondb.DbError).to_string(),
    "ConnectError: refused",
  )
  assert_eq(
    (QueryError("bad sql") : @moondb.DbError).to_string(),
    "QueryError: bad sql",
  )
  assert_eq(
    (TypeError("not Int") : @moondb.DbError).to_string(),
    "TypeError: not Int",
  )
  assert_eq(
    (Closed : @moondb.DbError).to_string(),
    "Closed: operation on a closed connection",
  )
}

///|
test "db error show matches to_string" {
  let e : @moondb.DbError = QueryError("x")
  assert_eq("\{e}", "QueryError: x")
}

///|
test "server error carries sqlstate, code and class" {
  let e : @moondb.DbError = @moondb.DbError::Server(@moondb.ServerDetail::{
    kind: @moondb.ErrorKind::Programming,
    sqlstate: Some("42P01"),
    code: None,
    message: "relation \"hero\" does not exist",
    detail: None,
    hint: None,
    severity: Some("ERROR"),
  })
  assert_eq(e.kind(), @moondb.ErrorKind::Programming)
  assert_eq(e.sqlstate(), Some("42P01"))
  assert_eq(e.code(), None)
  assert_eq(
    e.to_string(),
    "ServerError: relation \"hero\" does not exist [42P01]",
  )
}

///|
test "a mysql server error carries its errno" {
  let e : @moondb.DbError = @moondb.DbError::Server(@moondb.ServerDetail::{
    kind: @moondb.ErrorKind::Integrity,
    sqlstate: Some("23000"),
    code: Some(1062),
    message: "Duplicate entry 'x' for key 'k'",
    detail: None,
    hint: None,
    severity: None,
  })
  assert_eq(e.kind(), @moondb.ErrorKind::Integrity)
  assert_eq(e.sqlstate(), Some("23000"))
  assert_eq(e.code(), Some(1062))
  assert_eq(
    e.to_string(),
    "ServerError: Duplicate entry 'x' for key 'k' [23000] (code 1062)",
  )
}

///|
test "non-server errors carry no sqlstate and a sensible class" {
  assert_eq(
    (ConnectError("down") : @moondb.DbError).kind(),
    @moondb.ErrorKind::Operational,
  )
  assert_eq(
    (QueryError("bad") : @moondb.DbError).kind(),
    @moondb.ErrorKind::Database,
  )
  assert_eq(
    (TypeError("wrong") : @moondb.DbError).kind(),
    @moondb.ErrorKind::Interface,
  )
  assert_eq((Closed : @moondb.DbError).kind(), @moondb.ErrorKind::Interface)
  assert_eq((QueryError("bad") : @moondb.DbError).sqlstate(), None)
  assert_eq((QueryError("bad") : @moondb.DbError).code(), None)
}

///|
test "classify_sqlstate maps the standard classes" {
  assert_eq(@moondb.classify_sqlstate("23505"), @moondb.ErrorKind::Integrity)
  assert_eq(@moondb.classify_sqlstate("42P01"), @moondb.ErrorKind::Programming)
  assert_eq(@moondb.classify_sqlstate("40001"), @moondb.ErrorKind::Operational)
  assert_eq(@moondb.classify_sqlstate("22012"), @moondb.ErrorKind::Data)
  assert_eq(@moondb.classify_sqlstate("08006"), @moondb.ErrorKind::Operational)
  assert_eq(@moondb.classify_sqlstate("0A000"), @moondb.ErrorKind::NotSupported)
  assert_eq(@moondb.classify_sqlstate("XX000"), @moondb.ErrorKind::Internal)
  assert_eq(@moondb.classify_sqlstate(""), @moondb.ErrorKind::Database)
  assert_eq(@moondb.classify_sqlstate("ZZ999"), @moondb.ErrorKind::Database)
}

///|
test "DbError implements moonward ErrorClassified across all variants" {
  assert_eq(
    @moonward.ErrorClassified::error_class(
      (@moondb.DbError::ConnectError("down") : @moondb.DbError),
    ),
    @moonward.Broken,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      (@moondb.DbError::Closed : @moondb.DbError),
    ),
    @moonward.Broken,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      (@moondb.DbError::TypeError("bad") : @moondb.DbError),
    ),
    @moonward.Refused,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      (@moondb.DbError::QueryError("bad") : @moondb.DbError),
    ),
    @moonward.Refused,
  )

  let mk_server = (kind : @moondb.ErrorKind, st : String?) => {
    @moondb.DbError::Server(@moondb.ServerDetail::{
      kind,
      sqlstate: st,
      code: None,
      message: "err",
      detail: None,
      hint: None,
      severity: None,
    })
  }
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Operational, Some("40001")),
    ),
    @moonward.Exceeded,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Operational, Some("53300")),
    ),
    @moonward.Exceeded,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Operational, Some("54000")),
    ),
    @moonward.Exceeded,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Operational, Some("08006")),
    ),
    @moonward.Broken,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Operational, None),
    ),
    @moonward.Broken,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Internal, Some("XX000")),
    ),
    @moonward.Broken,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Integrity, Some("23505")),
    ),
    @moonward.Refused,
  )
  assert_eq(
    @moonward.ErrorClassified::error_class(
      mk_server(@moondb.ErrorKind::Programming, Some("42P01")),
    ),
    @moonward.Refused,
  )
}
