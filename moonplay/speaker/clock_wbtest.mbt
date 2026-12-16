///|
test "RTT subtracts server work and ignores reordered or impossible timestamps" {
  guard measure(10000L, 11000L, 11020L, 12020L) is Some(m) else {
    fail("valid measurement")
  }
  assert_eq(m.offset, 0L)
  assert_eq(m.rtt, 2000L)
  assert_eq(m.error_bound, 1000L)
  assert_true(measure(10L, 12L, 13L, 9L) is None)
  assert_true(measure(10L, 12L, 11L, 14L) is None)
  assert_true(measure(10L, 12L, 16L, 13L) is None)
  assert_true(measure(10L, 12L, 13L, 150000L) is None)
  assert_true(measure(10L, -9223372036854775808L, 13L, 15L) is None)
}

///|
test "a sustained Wi-Fi delay shift selects the cleanest outlier" {
  let gate = RttGate::new()
  for _ in 0..<3 {
    assert_true(
      gate.accept(measure(10000L, 11000L, 11020L, 12020L).unwrap()) is Some(_),
    )
  }
  for rtt in [35000L, 13000L, 28000L, 41000L, 38000L, 39000L, 20000L] {
    let sample = measure(30000L, 36500L, 36520L, 30020L + rtt).unwrap()
    assert_true(gate.accept(sample) is None)
  }
  let chosen = gate
    .accept(measure(50000L, 51000L, 51020L, 92020L).unwrap())
    .unwrap()
  assert_eq(chosen.rtt, 13000L)
  assert_eq(chosen.offset, 0L)
  assert_eq(gate.window, [13000L])
}

///|
test "4 us LAN RTT and scheduling jitter stay within 200 us at 500 ms lookahead" {
  let clock = Clock::new()
  let gate = RttGate::new()
  let offset = -800000000000L
  let mut client = 1000000L
  let jitter = [0L, 8L, -12L, 15L, -6L, 11L, -14L, 9L, -4L, 13L]
  for i in 0..<40 {
    client += if i < 6 { 20000L } else { 500000L }
    let t2 = client + 2L + jitter[i % 10] + offset
    let sample = gate
      .accept(measure(client, t2, t2 + 1L, client + 5L).unwrap())
      .unwrap()
    assert_eq(sample.error_bound, 50L)
    assert_true(clock.update(sample))
    if i >= 6 {
      let future = client + 500000L
      assert_true((clock.server_time(future) - (future + offset)).abs() < 200L)
    }
  }
}

///|
test "clock rejects duplicates, gates a spike, then reanchors on three same-direction steps" {
  let clock = Clock::new()
  let add = (t : Int64, offset : Int64) => {
    clock.update({ offset, received: t, rtt: 100L, error_bound: 50L, })
  }
  for i in 1..<9 {
    assert_true(add(i.to_int64() * 100000L, 500L))
  }
  assert_false(add(800000L, 70000L))
  assert_false(add(700000L, 70000L))
  assert_true(add(900000L, 120500L))
  assert_eq(clock.server_time(900000L), 900500L)
  assert_true(add(1000000L, -119500L))
  assert_true(add(1100000L, -119500L))
  assert_eq(clock.server_time(1100000L), 1100500L)
  assert_true(add(1200000L, -119500L))
  assert_eq(clock.count, 1)
  assert_eq(clock.server_time(1200000L), 1080500L)
}

///|
test "a delayed WS reply cannot satisfy a newer query, and UDP falls back when stale" {
  let sync = Sync::new()
  sync.pending_t1 = Some(1000000L)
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
