// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A coarse failure class following PEP 249 / ISO SQLSTATE.
#derive(Eq, Debug)
pub(all) enum ErrorKind {
  Interface
  Database
  Data
  Operational
  Integrity
  Programming
  Internal
  NotSupported
}

///|
pub extend ErrorKind with Eq::{not_equal, equal}

///|
pub extend ErrorKind with Debug::{to_repr}

///|
/// Lowercase name of the class for logs and test output.
pub fn ErrorKind::to_string(self : ErrorKind) -> String {
  match self {
    Interface => "interface"
    Database => "database"
    Data => "data"
    Operational => "operational"
    Integrity => "integrity"
    Programming => "programming"
    Internal => "internal"
    NotSupported => "not-supported"
  }
}

///|
/// Structured server-reported error detail.
pub(all) struct ServerDetail {
  kind : ErrorKind
  sqlstate : String?
  code : Int32?
  message : String
  detail : String?
  hint : String?
  severity : String?
}

///|
/// The single database-layer error raised by every fallible operation.
pub(all) suberror DbError {
  ConnectError(String)
  QueryError(String)
  TypeError(String)
  Closed
  Server(ServerDetail)
}

///|
/// One-line rendering of the error.
pub fn DbError::to_string(self : DbError) -> String {
  match self {
    ConnectError(m) => "ConnectError: " + m
    QueryError(m) => "QueryError: " + m
    TypeError(m) => "TypeError: " + m
    Closed => "Closed: operation on a closed connection"
    Server(d) => {
      let mut s = "ServerError: " + d.message
      match d.sqlstate {
        Some(st) => s = s + " [" + st + "]"
        None => ()
      }
      match d.code {
        Some(code) => s = s + " (code " + code.to_string() + ")"
        None => ()
      }
      s
    }
  }
}

///|
/// Coarse failure class for any `DbError`.
pub fn DbError::kind(self : DbError) -> ErrorKind {
  match self {
    ConnectError(_) => Operational
    QueryError(_) => Database
    TypeError(_) => Interface
    Closed => Interface
    Server(d) => d.kind
  }
}

///|
/// Five-character SQLSTATE if reported by the server.
pub fn DbError::sqlstate(self : DbError) -> String? {
  match self {
    Server(d) => d.sqlstate
    _ => None
  }
}

///|
/// Vendor error number if reported by the server.
pub fn DbError::code(self : DbError) -> Int32? {
  match self {
    Server(d) => d.code
    _ => None
  }
}

///|
/// Classify a five-character SQLSTATE into an `ErrorKind`.
pub fn classify_sqlstate(state : String) -> ErrorKind {
  if state.length() < 2 {
    return Database
  }
  let class = state[0:2].to_owned()
  if class == "08" {
    Operational
  } else if class == "0A" {
    NotSupported
  } else if class == "0B" {
    Operational
  } else if class == "21" || class == "22" {
    Data
  } else if class == "23" {
    Integrity
  } else if class == "25" {
    Operational
  } else if class == "26" || class == "27" || class == "2B" || class == "2D" {
    Programming
  } else if class == "2F" {
    Internal
  } else if class == "28" {
    Operational
  } else if class == "34" || class == "3B" || class == "3D" || class == "3F" {
    Programming
  } else if class == "38" || class == "39" {
    Internal
  } else if class == "40" {
    Operational
  } else if class == "42" || class == "44" {
    Programming
  } else if class == "53" || class == "54" || class == "55" || class == "57" {
    Operational
  } else if class == "58" || class == "F0" || class == "XX" {
    Internal
  } else {
    Database
  }
}

///|
pub impl Show for DbError with fn output(self : DbError, logger : &Logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
pub extend DbError with Show::{output}

///|
pub impl @moonward.ErrorClassified for DbError with fn error_class(self) {
  match self {
    ConnectError(_) | Closed => @moonward.Broken
    Server(d) =>
      match d.kind {
        Operational =>
          match d.sqlstate {
            Some(st) =>
              if st.has_prefix("40") ||
                st.has_prefix("53") ||
                st.has_prefix("54") {
                @moonward.Exceeded
              } else {
                @moonward.Broken
              }
            None => @moonward.Broken
          }
        Internal => @moonward.Broken
        Interface | Database | Data | Integrity | Programming | NotSupported =>
          @moonward.Refused
      }
    TypeError(_) | QueryError(_) => @moonward.Refused
  }
}

///|
pub extend DbError with @moonward.ErrorClassified::{error_class}
