///|
test "mDNS uses the link-local IPv4 multicast group" {
  assert_eq(group_addr().to_string(), "224.0.0.251:5353")
}
