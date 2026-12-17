///|
test "write pressure grows the scheduling horizon, backs off and recovers Opus in place" {
  let r = Room::new("home", "Home", 0L, None)
  let p = Player::new({
    id: "1",
    name: "test",
    capacity: 0,
    format: @core.opus_format(),
  })
  r.players["1"] = p
  for _ in 0..<5 {
    p.observe_write(140000L)
    r.tune()
  }
  assert_eq(p.buffer_extra, 400000L)
  assert_eq(r.prepare_ahead(), 400000L)
  if r.encoder is Some(_) {
    assert_eq(r.bitrate, 64000)
  }
  for _ in 0..<40 {
    r.tune()
  }
  assert_eq(p.buffer_extra, 0L)
  if r.encoder is Some(_) {
    assert_eq(r.bitrate, 256000)
  }
}

///|
test "receiver feedback and acknowledgements are distinct from desired settings" {
  let r = test_room()
  let p = Player::new({
    id: "a",
    name: "desk",
    capacity: 0,
    format: test_pcm(),
  })
  r.players["a"] = p
  assert_true(p.command(Volume(42), 10L))
  assert_true(p.command(ChannelRole("left"), 10L))
  let telemetry : @core.Message = {
    kind: "client/state",
    payload: {
      "player": { "volume": 80, "channel_role": "right", "disruptions": 1 },
    },
  }
  p.update_state(telemetry, now=20L)
  assert_eq(p.role, "left")
  assert_eq(p.volume, 42)
  assert_true(
    p.reported.json() is { "volume": 80, "channel_role": "right", .. },
  )
  assert_true(p.pending_commands() is ["volume", "set_channel_role"])
  r.tune()
  assert_eq(p.buffer_extra, 100000L)
  p.update_state(telemetry, now=2100000L)
  assert_eq(p.role, "right")
  assert_eq(p.volume, 80)
  assert_true(p.pending_commands() is [])
  r.tune()
  assert_eq(p.buffer_extra, 90000L)
}
