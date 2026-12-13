// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "url_encode percent-encodes reserved bytes via moonurl" {
  assert_eq(url_encode(@utf8.encode("abc-123._~")), "abc-123._~")
  assert_eq(
    url_encode(@utf8.encode("a b&c/你好")),
    "a%20b%26c%2F%E4%BD%A0%E5%A5%BD",
  )
}
