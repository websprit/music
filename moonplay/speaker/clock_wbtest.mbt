///|
test "a delayed WS reply cannot satisfy a newer query, and UDP falls back when stale" {
  let sync = Sync::new()
  ignore(sync.begin_ws(1000000L))
  let msg : @core.Message = {
    kind: "server/time",
    payload: {
      "client_transmitted": @core.time_number(500000L),
      "server_received": @core.time_number(1000050L),
      "server_transmitted": @core.time_number(1000060L),
    },
  }
  sync.on_time(msg, 1000110L)
  assert_eq(sync.ws_samples, 0)
  msg.payload["client_transmitted"] = @core.time_number(1000000L)
  sync.on_time(msg, 1000110L)
  assert_eq(sync.ws_samples, 1)
  assert_true(
    sync.udp.update({
      received: 1000000L,
      rtt: 100L,
      error_bound: 50L,
      offset: 10L,
    }),
  )
  assert_eq(sync.current(1200000L).unwrap().server_time(1200000L), 1200010L)
  assert_eq(sync.current(2600000L).unwrap().server_time(2600000L), 2600000L)
  assert_true(sync.current(5000000L) is None)
}
