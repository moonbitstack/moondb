// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A statement whose `:name` parameters have been rewritten to a dialect's
/// positional placeholder syntax, alongside the ordered slot names.
pub(all) struct Named {
  sql : String
  slots : Array[String]
}

///|
/// Rewrite `:name` parameters in `sql` using a built-in `Dialect`.
pub fn rewrite_named(
  sql : String,
  dialect : @spec.Dialect,
) -> Named raise @spec.DbError {
  scan_named(sql, dialect.spec())
}

///|
/// Rewrite `:name` parameters in `sql` using any open `DialectSpec`.
pub fn rewrite_named_spec(
  sql : String,
  spec : @spec.DialectSpec,
) -> Named raise @spec.DbError {
  scan_named(sql, spec)
}

///|
pub fn Named::names(self : Named) -> Array[String] {
  let out : Array[String] = []
  for name in self.slots {
    if !out.contains(name) {
      out.push(name)
    }
  }
  out
}

///|
pub fn Named::arity(self : Named) -> Int32 {
  self.slots.length()
}

///|
pub fn Named::is_named(self : Named) -> Bool {
  !self.slots.is_empty()
}

///|
pub fn Named::bind(
  self : Named,
  args : Map[String, @spec.Value],
) -> Array[@spec.Value] raise @spec.DbError {
  let out : Array[@spec.Value] = []
  for name in self.slots {
    match args.get(name) {
      Some(v) => out.push(v)
      None => raise @spec.TypeError("missing parameter :" + name)
    }
  }
  for name in args.keys() {
    if !self.slots.contains(name) {
      raise @spec.TypeError("unexpected parameter :" + name)
    }
  }
  out
}

///|
fn scan_named(
  sql : String,
  spec : @spec.DialectSpec,
) -> Named raise @spec.DbError {
  let sb = StringBuilder()
  let slots : Array[String] = []
  let numbers : Map[String, Int32] = Map([])
  let n = sql.length()
  let mut i = 0
  let mut saw_question = false
  let allow_question = !spec.reuses_placeholder()
  let reuses = spec.reuses_placeholder()
  while i < n {
    let c = sql[i]
    if c == '\'' {
      i = copy_quoted(sb, sql, i, spec)
    } else if c == '"' {
      i = copy_delimited(sb, sql, i, '"')
    } else if c == '`' && spec.ident_quote_open == "`" {
      i = copy_delimited(sb, sql, i, '`')
    } else if c == '[' && spec.ident_quote_open == "[" {
      i = copy_bracketed(sb, sql, i)
    } else if c == '$' && (spec.dollar_quotes || spec.backslash_escapes) {
      let end = dollar_quote_end(sql, i)
      if end < 0 {
        sb.write_char('$')
        i += 1
      } else {
        copy_span(sb, sql, i, end)
        i = end
      }
    } else if c == '-' && i + 1 < n && sql[i + 1] == '-' {
      i = copy_line_comment(sb, sql, i)
    } else if c == '#' && spec.hash_line_comments {
      i = copy_line_comment(sb, sql, i)
    } else if c == '/' && i + 1 < n && sql[i + 1] == '*' {
      i = copy_block_comment(sb, sql, i, spec.nested_block_comments)
    } else if c == '?' && allow_question {
      if !slots.is_empty() {
        raise @spec.QueryError(
          "statement mixes ? and :name parameters at offset " + i.to_string(),
        )
      }
      saw_question = true
      sb.write_char('?')
      i += 1
    } else if c == ':' && i + 1 < n && sql[i + 1] == ':' {
      sb.write_char(':')
      sb.write_char(':')
      i += 2
    } else if c == ':' && i + 1 < n && sql[i + 1] == '=' {
      sb.write_char(':')
      sb.write_char('=')
      i += 2
    } else if c == ':' && i + 1 < n && is_name_start(sql[i + 1]) {
      if saw_question {
        raise @spec.QueryError(
          "statement mixes ? and :name parameters at offset " + i.to_string(),
        )
      }
      let start = i + 1
      let mut end = start
      while end < n && is_name_part(sql[end]) {
        end += 1
      }
      let name = sql[start:end].to_owned()
      if reuses {
        match numbers.get(name) {
          Some(k) => push_str(sb, spec.placeholder(k))
          None => {
            let k = slots.length() + 1
            numbers.set(name, k)
            slots.push(name)
            push_str(sb, spec.placeholder(k))
          }
        }
      } else {
        slots.push(name)
        push_str(sb, spec.placeholder(slots.length()))
      }
      i = end
    } else {
      sb.write_char(c.unsafe_to_char())
      i += 1
    }
  }
  { sql: sb.to_string(), slots, }
}

///|
fn is_name_start(c : UInt16) -> Bool {
  let ci = c.to_int()
  (ci >= 65 && ci <= 90) || (ci >= 97 && ci <= 122) || ci == 95
}

///|
fn is_name_part(c : UInt16) -> Bool {
  is_name_start(c) ||
  ({
    let ci = c.to_int()
    ci >= 48 && ci <= 57
  })
}

///|
fn copy_span(
  sb : StringBuilder,
  sql : String,
  from : Int32,
  to : Int32,
) -> Unit {
  for i in from..<to {
    sb.write_char(sql[i].unsafe_to_char())
  }
}

///|
fn copy_delimited(
  sb : StringBuilder,
  sql : String,
  start : Int32,
  quote : UInt16,
) -> Int32 {
  let n = sql.length()
  let mut i = start + 1
  sb.write_char(quote.unsafe_to_char())
  while i < n {
    let d = sql[i]
    sb.write_char(d.unsafe_to_char())
    if d == quote {
      if i + 1 < n && sql[i + 1] == quote {
        sb.write_char(quote.unsafe_to_char())
        i += 2
        continue
      }
      return i + 1
    }
    i += 1
  }
  i
}

///|
fn copy_bracketed(sb : StringBuilder, sql : String, start : Int32) -> Int32 {
  let n = sql.length()
  let mut i = start + 1
  sb.write_char('[')
  while i < n {
    let d = sql[i]
    sb.write_char(d.unsafe_to_char())
    if d == ']' {
      if i + 1 < n && sql[i + 1] == ']' {
        sb.write_char(']')
        i += 2
        continue
      }
      return i + 1
    }
    i += 1
  }
  i
}

///|
fn copy_quoted(
  sb : StringBuilder,
  sql : String,
  start : Int32,
  spec : @spec.DialectSpec,
) -> Int32 {
  let n = sql.length()
  let escapes = spec.backslash_escapes ||
    (spec.dollar_quotes && start > 0 && is_escape_prefix(sql, start))
  let mut i = start + 1
  sb.write_char('\'')
  while i < n {
    let d = sql[i]
    sb.write_char(d.unsafe_to_char())
    if escapes && d == '\\' && i + 1 < n {
      sb.write_char(sql[i + 1].unsafe_to_char())
      i += 2
      continue
    }
    if d == '\'' {
      if i + 1 < n && sql[i + 1] == '\'' {
        sb.write_char('\'')
        i += 2
        continue
      }
      return i + 1
    }
    i += 1
  }
  i
}

///|
fn is_escape_prefix(sql : String, start : Int32) -> Bool {
  if start == 0 {
    return false
  }
  let p = sql[start - 1]
  if p != 'E' && p != 'e' {
    return false
  }
  start < 2 || !is_name_part(sql[start - 2])
}

///|
fn copy_line_comment(sb : StringBuilder, sql : String, start : Int32) -> Int32 {
  let n = sql.length()
  let mut i = start
  while i < n && sql[i] != '\n' {
    sb.write_char(sql[i].unsafe_to_char())
    i += 1
  }
  if i < n {
    sb.write_char('\n')
    i += 1
  }
  i
}

///|
fn copy_block_comment(
  sb : StringBuilder,
  sql : String,
  start : Int32,
  nested : Bool,
) -> Int32 {
  let n = sql.length()
  let mut i = start + 2
  sb.write_char('/')
  sb.write_char('*')
  let mut depth = 1
  while i < n && depth > 0 {
    if i + 1 < n && sql[i] == '/' && sql[i + 1] == '*' && nested {
      depth += 1
      sb.write_char('/')
      sb.write_char('*')
      i += 2
    } else if i + 1 < n && sql[i] == '*' && sql[i + 1] == '/' {
      depth -= 1
      sb.write_char('*')
      sb.write_char('/')
      i += 2
    } else {
      sb.write_char(sql[i].unsafe_to_char())
      i += 1
    }
  }
  i
}

///|
fn dollar_quote_end(sql : String, start : Int32) -> Int32 {
  let n = sql.length()
  let mut i = start + 1
  if i < n && sql[i] == '$' {
    return copy_dollar_body(sql, start, i + 1)
  }
  if i >= n || !is_name_start(sql[i]) {
    return -1
  }
  while i < n {
    let c = sql[i]
    if c == '$' {
      return copy_dollar_body(sql, start, i + 1)
    }
    if !is_name_part(c) {
      return -1
    }
    i += 1
  }
  -1
}

///|
fn copy_dollar_body(sql : String, start : Int32, body_start : Int32) -> Int32 {
  let tag = sql[start:body_start].to_owned()
  let close = find_sub(tag, sql, body_start)
  if close < 0 {
    sql.length()
  } else {
    close + tag.length()
  }
}

///|
fn find_sub(needle : String, hay : String, from : Int32) -> Int32 {
  let hn = hay.length()
  let nn = needle.length()
  if nn == 0 {
    return from
  }
  let mut i = from
  while i + nn <= hn {
    let mut j = 0
    while j < nn && hay[i + j] == needle[j] {
      j += 1
    }
    if j == nn {
      return i
    }
    i += 1
  }
  -1
}

///|
fn push_str(sb : StringBuilder, s : String) -> Unit {
  for i in 0..<s.length() {
    sb.write_char(s[i].unsafe_to_char())
  }
}
