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
