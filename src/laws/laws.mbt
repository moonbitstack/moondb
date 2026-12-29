// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
pub fn pool_headroom(
  active : Int32,
  idle : Int32,
  max_conns : Int32,
) -> Int32 where {
  proof_require: valid_pool_counts(active, idle, max_conns),
  proof_ensure: r => r >= 0 && active + idle + r == max_conns,
} {
  max_conns - active - idle
}

///|
#proof_pure
pub fn can_acquire(active : Int32, max_conns : Int32) -> Bool {
  active >= 0 && active < max_conns
}

///|
pub fn savepoint_depth(
  depth : Int32,
  begins : Int32,
  releases : Int32,
) -> Int32 where {
  proof_require: depth >= 0 &&
  begins >= 0 &&
  releases >= 0 &&
  depth + begins >= releases,
  proof_ensure: r => r >= 0 && r == depth + begins - releases,
} {
  depth + begins - releases
}

///|
pub fn pool_release_preserves_bound(
  active : Int32,
  idle : Int32,
  max_conns : Int32,
) -> Bool where {
  proof_require: valid_pool_counts(active, idle, max_conns) && active >= 1,
  proof_ensure: r => r,
} {
  active - 1 >= 0 && active - 1 + (idle + 1) <= max_conns
}

///|
pub fn pool_acquire_preserves_bound(
  active : Int32,
  idle : Int32,
  max_conns : Int32,
) -> Bool where {
  proof_require: valid_pool_counts(active, idle, max_conns) && idle >= 1,
  proof_ensure: r => r,
} {
  idle - 1 >= 0 && active + 1 + (idle - 1) <= max_conns
}

///|
pub fn pool_overflow_headroom(
  live : Int32,
  max_size : Int32,
  overflow : Int32,
) -> Int32 where {
  proof_require: max_size >= 1 &&
  overflow >= 0 &&
  live >= 0 &&
  live <= max_size + overflow,
  proof_ensure: r => r >= 0 && live + r == max_size + overflow,
} {
  max_size + overflow - live
}

///|
pub fn stmt_cache_next_len(
  len : Int32,
  cap : Int32,
) -> Int32 where {
  proof_require: valid_cache_state(len, cap),
  proof_ensure: r => r >= 1 && r <= cap,
} {
  if len >= cap {
    cap
  } else {
    len + 1
  }
}

///|
pub fn stmt_cache_evict_preserves_bound(
  len : Int32,
  cap : Int32,
) -> Bool where {
  proof_require: valid_cache_state(len, cap) && len >= 1,
  proof_ensure: r => r,
} {
  len - 1 >= 0 && len - 1 <= cap
}

///|
pub fn cursor_watermarks_gap(
  low : Int32,
  high : Int32,
) -> Int32 where {
  proof_require: valid_watermarks(low, high),
  proof_ensure: r => r >= 0 && low + r == high,
} {
  high - low
}

///|
pub fn cursor_batch_take(
  remaining : Int32,
  batch : Int32,
) -> Int32 where {
  proof_require: remaining >= 0 && batch >= 1,
  proof_ensure: r => r >= 0 && r <= batch && r <= remaining,
} {
  if remaining < batch {
    remaining
  } else {
    batch
  }
}

///|
pub fn knob_override_idempotent(
  base : Int32,
  override_val : Int32,
  has_override : Bool,
) -> Int32 where {
  proof_require: base >= 0 && override_val >= 0,
  proof_ensure: r => {
    (has_override && r == override_val) || (!has_override && r == base)
  },
} {
  if has_override {
    override_val
  } else {
    base
  }
}

///|
pub fn comment_frame_len(
  sql_len : Int32,
  body_len : Int32,
) -> Int32 where {
  proof_require: sql_len >= 0 && body_len >= 1,
  proof_ensure: r => r >= sql_len + 5 && r == sql_len + 5 + body_len,
} {
  sql_len + 5 + body_len
}

///|
pub fn pipeline_pending_count(
  sent : Int32,
  acked : Int32,
) -> Int32 where {
  proof_require: sent >= 0 && acked >= 0 && sent >= acked,
  proof_ensure: r => r >= 0 && acked + r == sent,
} {
  sent - acked
}
