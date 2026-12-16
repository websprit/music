///|
fn Room::control_playback(self : Room, value : Json, now : Int64) -> Unit raise {
  match self.resolve(value) {
    Volume(v) => self.set_volume(v, now)
    Mute(v) => self.set_mute(v, now)
    Playback(cmd) => self.apply(cmd, now)
  }
}

///|
test "match volume equalization and clipped offset redistribution in the Rust coordinator" {
  assert_eq(group_levels([90, 10], 75, false), [75, 75])
  assert_eq(group_levels([90, 10], 75, true), [100, 50])
  assert_eq(group_levels([10, 90], 25, true), [0, 50])
  for levels in [[90, 10, 20, 98], [100, 100, 0], [1, 2, 3, 4, 5], [33, 25, 11]] {
    for target in 0..<101 {
      let out = group_levels(levels, target, true)
      assert_true(out.iter().all(v => v >= 0 && v <= 100))
      assert_eq(out.fold(init=0, (a, b) => a + b), target * levels.length())
    }
  }
}

///|
test "queued commands survive a stale echo, a real acknowledgement or timeout releases local control" {
  let p = Player::new({ id: "a", name: "A", capacity: 0, format: test_pcm(), })
  assert_true(p.command(Volume(0), 1000L))
  assert_true(p.command(Mute(true), 1000L))
  let old : @core.Message = {
    kind: "client/state",
    payload: { "player": { "volume": 100, "muted": false } },
  }
  p.update_state(old, now=2000L)
  assert_eq(p.volume, 0)
  assert_true(p.muted)
  p.update_state(
    { kind: "client/state", payload: { "player": { "volume": 0 } }, },
    now=3000L,
  )
  p.update_state(old, now=4000L)
  assert_eq(p.volume, 100)
  assert_true(p.muted)
  p.update_state(old, now=2001000L)
  assert_false(p.muted)
}

///|
test "joining a group respects explicit silence even before playback starts" {
  let r = test_room()
  r.control_playback({ "command": "volume", "volume": 64 }, 0L)
  r.control_playback(
    { "command": "volume_relative", "volume_relative": -9 },
    0L,
  )
  r.control_playback({ "command": "mute" }, 0L)
  assert_eq(r.levels(), (55, true))
  let p = Player::new({ id: "k", name: "K", capacity: 0, format: test_pcm(), })
  r.players["k"] = p
  r.push_settings(p, 0L)
  assert_eq(r.levels(), (55, true))
  assert_true(
    p.out.try_get() is Some(Text(m)) &&
    @core.Message::decode(m).payload
    is { "player": { "command": "mute", "mute": true, .. }, .. },
  )
  assert_true(
    p.out.try_get() is Some(Text(v)) &&
    @core.Message::decode(v).payload
    is { "player": { "command": "volume", "volume": 55, .. }, .. },
  )
  r.control_playback({ "command": "toggle_mute" }, 0L)
  r.control_playback(
    { "command": "volume_relative", "volume_relative": 2147483647 },
    0L,
  )
  assert_eq(r.levels(), (100, false))
  r.control_playback(
    { "command": "volume_relative", "volume_relative": -2147483648 },
    0L,
  )
  assert_eq(r.levels(), (0, false))
}
