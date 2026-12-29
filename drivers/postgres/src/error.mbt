// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Server error decoding, CommandComplete tag parsing, and SQL identifier/literal quoting.

///|
/// Parse an ErrorResponse payload into its structured [`@moondb.ServerDetail`].
fn parse_error_detail(payload : Bytes) -> @moondb.ServerDetail {
  let r = ByteReader::new(payload)
  let mut severity = ""
  let mut state = ""
  let mut message = ""
  let mut detail = ""
  let mut hint = ""
  for ;; {
    let field = r.u8() catch { _ => 0 }
    if field == 0 {
      break
    }
    let value = r.cstring() catch { _ => "" }
    match field {
      83 => severity = value // 'S'
      67 => state = value // 'C'
      77 => message = value // 'M'
      68 => detail = value // 'D'
      72 => hint = value // 'H'
      _ => ()
    }
  }
  @moondb.ServerDetail::{
    kind: @moondb.classify_sqlstate(state),
    sqlstate: if state == "" {
      None
    } else {
      Some(state)
    },
    code: None,
    message,
    detail: if detail == "" {
      None
    } else {
      Some(detail)
    },
    hint: if hint == "" {
      None
    } else {
      Some(hint)
    },
    severity: if severity == "" {
      None
    } else {
      Some(severity)
    },
  }
}

///|
/// One-line rendering of a server detail on the startup path.
fn server_message(d : @moondb.ServerDetail) -> String {
  let mut prefix = ""
  match d.severity {
    Some(sev) => prefix = sev
    None => ()
  }
  match d.sqlstate {
    Some(state) =>
      prefix = if prefix == "" { state } else { prefix + " " + state }
    None => ()
  }
  if prefix == "" {
    d.message
  } else {
    prefix + ": " + d.message
  }
}

///|
/// The trailing count in a CommandComplete tag (`INSERT 0 5` → 5).
fn command_tag_rows(tag : String) -> Int64 {
  let mut last_start = 0
  for i in 0..<tag.length() {
    if tag[i] == ' ' {
      last_start = i + 1
    }
  }
  let last = tag[last_start:tag.length()].to_owned()
  match parse_int64(last) {
    Some(n) => n
    None => 0
  }
}

///|
/// Quote an SQL identifier with double quotes, doubling any embedded quote.
fn quote_ident(name : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  for i in 0..<name.length() {
    if name[i].to_int() == 34 {
      sb.write_char('"')
    }
    sb.write_char(name[i].unsafe_to_char())
  }
  sb.write_char('"')
  sb.to_string()
}

///|
/// Escape a string literal's body by doubling single quotes.
fn escape_sql_literal(s : String) -> String {
  let sb = StringBuilder()
  for i in 0..<s.length() {
    if s[i].to_int() == 39 {
      sb.write_char('\'')
    }
    sb.write_char(s[i].unsafe_to_char())
  }
  sb.to_string()
}

///|
/// Format PostgreSQL `BEGIN` statement from `@moondb.TxOptions`.
pub fn format_begin_sql(opts : @moondb.TxOptions) -> String {
  let parts : Array[String] = ["BEGIN"]
  match opts.isolation {
    Some(@moondb.IsolationLevel::ReadUncommitted) =>
      parts.push("ISOLATION LEVEL READ UNCOMMITTED")
    Some(@moondb.IsolationLevel::ReadCommitted) =>
      parts.push("ISOLATION LEVEL READ COMMITTED")
    Some(@moondb.IsolationLevel::RepeatableRead) =>
      parts.push("ISOLATION LEVEL REPEATABLE READ")
    Some(@moondb.IsolationLevel::Serializable) =>
      parts.push("ISOLATION LEVEL SERIALIZABLE")
    Some(@moondb.IsolationLevel::Snapshot) =>
      parts.push("ISOLATION LEVEL REPEATABLE READ")
    None => ()
  }
  match opts.access {
    @moondb.AccessMode::ReadOnly => parts.push("READ ONLY")
    @moondb.AccessMode::ReadWrite => parts.push("READ WRITE")
  }
  if opts.deferrable {
    parts.push("DEFERRABLE")
  }
  parts.join(" ")
}
