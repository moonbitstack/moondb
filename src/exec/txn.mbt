// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn savepoint_name(level : Int32) -> String {
  "moondb_sp_" + level.to_string()
}

///|
/// Explicit synchronous savepoint handle rendered through `DialectSpec` templates.
pub struct Savepoint[T] {
  driver : T
  name : String
  spec : @spec.DialectSpec
  mut active : Bool
}

///|
pub fn[T : @spec.Driver] Savepoint::begin(
  driver : T,
  name : String,
) -> Savepoint[T] raise @spec.DbError {
  let spec = driver.spec()
  driver.execute(spec.savepoint_begin + name, []) |> ignore
  { driver, name, spec, active: true, }
}

///|
pub fn[T] Savepoint::name(self : Savepoint[T]) -> String {
  self.name
}

///|
pub fn[T : @spec.Driver] Savepoint::release(
  self : Savepoint[T],
) -> Unit raise @spec.DbError {
  if !self.active {
    return
  }
  self.active = false
  if !self.spec.savepoint_release.is_empty() {
    self.driver.execute(self.spec.savepoint_release + self.name, []) |> ignore
  }
}

///|
pub fn[T : @spec.Driver] Savepoint::rollback(
  self : Savepoint[T],
) -> Unit raise @spec.DbError {
  if !self.active {
    return
  }
  self.active = false
  self.driver.execute(self.spec.savepoint_rollback + self.name, []) |> ignore
  if !self.spec.savepoint_release.is_empty() {
    self.driver.execute(self.spec.savepoint_release + self.name, []) |> ignore
  }
}

///|
/// Explicit asynchronous savepoint handle rendered through `DialectSpec` templates.
pub struct AsyncSavepoint[T] {
  driver : T
  name : String
  spec : @spec.DialectSpec
  mut active : Bool
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncSavepoint::begin(
  driver : T,
  name : String,
) -> AsyncSavepoint[T] raise @spec.DbError {
  let spec = driver.spec()
  driver.execute(spec.savepoint_begin + name, []) |> ignore
  { driver, name, spec, active: true, }
}

///|
pub fn[T] AsyncSavepoint::name(self : AsyncSavepoint[T]) -> String {
  self.name
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncSavepoint::release(
  self : AsyncSavepoint[T],
) -> Unit raise @spec.DbError {
  if !self.active {
    return
  }
  self.active = false
  if !self.spec.savepoint_release.is_empty() {
    self.driver.execute(self.spec.savepoint_release + self.name, []) |> ignore
  }
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncSavepoint::rollback(
  self : AsyncSavepoint[T],
) -> Unit raise @spec.DbError {
  if !self.active {
    return
  }
  self.active = false
  self.driver.execute(self.spec.savepoint_rollback + self.name, []) |> ignore
  if !self.spec.savepoint_release.is_empty() {
    self.driver.execute(self.spec.savepoint_release + self.name, []) |> ignore
  }
}

///|
/// Nesting synchronous transaction bracket using `DialectSpec` savepoints.
pub struct Txn[T] {
  driver : T
  mut depth : Int32
}

///|
pub fn[T] Txn::new(driver : T) -> Txn[T] {
  { driver, depth: 0, }
}

///|
pub fn[T] Txn::driver(self : Txn[T]) -> T {
  self.driver
}

///|
pub fn[T] Txn::depth(self : Txn[T]) -> Int32 {
  self.depth
}

///|
pub fn[T] Txn::is_open(self : Txn[T]) -> Bool {
  self.depth > 0
}

///|
pub fn[T : @spec.Driver] Txn::run(
  self : Txn[T],
  body : (Txn[T]) -> Unit raise @spec.DbError,
) -> Unit raise @spec.DbError {
  self.run_with(@spec.TxOptions::default(), body)
}

///|
pub fn[T : @spec.Driver] Txn::run_with(
  self : Txn[T],
  opts : @spec.TxOptions,
  body : (Txn[T]) -> Unit raise @spec.DbError,
) -> Unit raise @spec.DbError {
  let level = self.depth
  let sp : Savepoint[T]? = if level == 0 {
    self.driver.begin_with(opts)
    None
  } else {
    Some(Savepoint::begin(self.driver, savepoint_name(level)))
  }
  self.depth = level + 1
  let outcome = try {
    body(self)
    Ok(())
  } catch {
    e => Err(e)
  }
  self.depth = level
  match outcome {
    Ok(_) =>
      match sp {
        None => self.driver.commit()
        Some(s) => s.release()
      }
    Err(e) => {
      match sp {
        None => self.driver.rollback()
        Some(s) => s.rollback()
      }
      raise e
    }
  }
}

///|
/// Asynchronous counterpart of `Txn`.
pub struct AsyncTxn[T] {
  driver : T
  mut depth : Int32
}

///|
pub fn[T] AsyncTxn::new(driver : T) -> AsyncTxn[T] {
  { driver, depth: 0, }
}

///|
pub fn[T] AsyncTxn::driver(self : AsyncTxn[T]) -> T {
  self.driver
}

///|
pub fn[T] AsyncTxn::depth(self : AsyncTxn[T]) -> Int32 {
  self.depth
}

///|
pub fn[T] AsyncTxn::is_open(self : AsyncTxn[T]) -> Bool {
  self.depth > 0
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncTxn::run(
  self : AsyncTxn[T],
  body : async (AsyncTxn[T]) -> Unit raise @spec.DbError,
) -> Unit raise @spec.DbError {
  self.run_with(@spec.TxOptions::default(), body)
}

///|
pub async fn[T : @spec.AsyncDriver] AsyncTxn::run_with(
  self : AsyncTxn[T],
  opts : @spec.TxOptions,
  body : async (AsyncTxn[T]) -> Unit raise @spec.DbError,
) -> Unit raise @spec.DbError {
  let level = self.depth
  let sp : AsyncSavepoint[T]? = if level == 0 {
    self.driver.begin_with(opts)
    None
  } else {
    Some(AsyncSavepoint::begin(self.driver, savepoint_name(level)))
  }
  self.depth = level + 1
  let outcome = try {
    body(self)
    Ok(())
  } catch {
    e => Err(e)
  }
  self.depth = level
  match outcome {
    Ok(_) =>
      match sp {
        None => self.driver.commit()
        Some(s) => s.release()
      }
    Err(e) => {
      match sp {
        None => self.driver.rollback()
        Some(s) => s.rollback()
      }
      raise e
    }
  }
}
