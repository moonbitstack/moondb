///|
test "moondb formal laws" {
  assert_eq(@laws.pool_headroom(2, 3, 10), 5)
  assert_true(@laws.can_acquire(2, 10))
  assert_false(@laws.can_acquire(10, 10))
  assert_eq(@laws.savepoint_depth(1, 2, 1), 2)
  assert_true(@laws.pool_release_preserves_bound(2, 3, 10))
}
