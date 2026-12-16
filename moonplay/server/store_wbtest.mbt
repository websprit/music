///|
/// Based on the Rust store round-trip and coordinator rollback cases.
/// A restart must not recreate WebSockets or keep stale hardware latency.
async test "persist explicit group settings and discard sessions and device telemetry" {
  let dir = @fs.tmpdir(prefix="moonplay-state")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  let store = StateStore::open(path, None, None)
  defer store.close()
  let m = store.load(None, 0L)
  assert_eq(m.revision, 0L)
  assert_false(@fs.exists(path))
  let room = m.default_room
  let p = Player::new({
    id: "one",
    name: "One",
    capacity: 0,
    format: test_pcm(),
  })
  room.players["one"] = p
  room.configured["one"] = true
  p.audio_latency_us = 23456
  room.group_volume = Some(0)
  room.group_mute = Some(false)
  room.preserve_offsets = true
  m.revision = 9007199254740993L
  room.timeline.epoch = Some(0L)
  store.save(m, 1600000L)
  let raw = @fs.read_file(path).text()
  assert_false(raw.contains("online"))
  assert_false(raw.contains("audio_latency"))
  let restored = store.load(None, 0L)
  assert_eq(restored.revision, 9007199254740993L)
  assert_true(restored.player("one") is None)
  assert_true(restored.default_room.configured.contains("one"))
  assert_true(restored.default_room.preserve_offsets)
  assert_eq(restored.default_room.group_mute, Some(false))
  assert_eq(restored.default_room.group_volume, Some(0))
  assert_eq(restored.default_room.timeline.first_frame, 48000L)
  assert_true(
    restored.snapshot(0L)
    is { "speakers": { "one": { "online": false, .. }, .. }, .. },
  )
}

///|
async test "malformed, oversized, symlink and foreign state files remain untouched" {
  let dir = @fs.tmpdir(prefix="moonplay-state-bad")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  let store = StateStore::open(path, None, None)
  defer store.close()
  for
    bad in [
      "", "{", "{}", "{\"revision\":1,\"groups\":{}}", "{\"rooms\":{},\"rooms\":{}}",
    ] {
    @fs.write_file(path, bad)
    assert_true((Some(store.load(None, 0L)) catch { _ => None }) is None)
    assert_eq(@fs.read_file(path).text(), bad)
  }
  @fs.write_file(path, Bytes::make(STATE_LIMIT + 1, 0x20))
  assert_true((Some(store.load(None, 0L)) catch { _ => None }) is None)
  @fs.remove(path)
  let other = dir + "/other"
  @fs.write_file(other, "original")
  @fs.symlink(path, target=other)
  assert_true((Some(store.load(None, 0L)) catch { _ => None }) is None)
  assert_true(
    (Some(store.save(Multiroom::new(None, 0L), 0L)) catch { _ => None }) is None,
  )
  assert_eq(@fs.read_file(other).text(), "original")
  assert_eq(@fs.readdir(dir).length(), 3)
}

///|
test "cold restore rejects unknown version, wrong input, missing default and duplicate members" {
  let state = Multiroom::new(None, 0L).checkpoint("tone", 0L)
  let room = state.rooms.get("default").unwrap()
  let invalid : Array[SavedState] = [
    { ..state, input: "file", },
    { ..state, format: "moonplay-rooms-v2", },
    { ..state, revision: -1L, },
    { ..state, rooms: { "other": room }, },
    { ..state, rooms: { "default": { ..room, file: true, } }, },
    { ..state, rooms: { "default": { ..room, frame: -1L, } }, },
    { ..state, rooms: { "default": { ..room, playback_state: "bad", } }, },
    { ..state, rooms: { "default": { ..room, volume: Some(101), } }, },
    { ..state, rooms: { "default": { ..room, members: ["a", "a"], } }, },
    {
      ..state,
      rooms: {
        "default": { ..room, members: ["a"], },
        "kitchen": { ..room, members: ["a"], },
      },
    },
  ]
  for bad in invalid {
    let m = Multiroom::new(None, 0L)
    assert_true((Some(m.restore(bad, "tone")) catch { _ => None }) is None)
  }
}

///|
async test "failed saves cannot flush an online player, dispatch commands or mutate room state" {
  let dir = @fs.tmpdir(prefix="moonplay-state-failure")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  let store = StateStore::open(path, None, None)
  defer store.close()
  let multi = store.load(None, @transport.now_us())
  let p = Player::new({
    id: "live",
    name: "Live",
    capacity: 0,
    format: test_pcm(),
  })
  multi.default_room.players["live"] = p
  multi.default_room.publish(0L, 600000L, Array::make(1920, 0))
  let queued = p.tracker.bytes
  assert_true(queued > 0)
  @fs.mkdir(path)
  @async.with_task_group() <| group => {
    let cases : Array[(Action, Json)] = [
      (Create, { "id": "other", "members": ["live"] }),
      (Update("default"), { "name": "renamed", "playback_state": "stopped" }),
      (Transport("default"), { "command": "pause" }),
      (Transport("default"), { "command": "volume", "volume": 8 }),
      (Transport("default"), { "command": "toggle_mute" }),
      (Members("default"), { "members": ["offline"] }),
    ]
    for (action, input) in cases {
      let result = Some(multi.change(action, input, Some(0L), group)) catch {
        SaveFailed => None
        err => raise err
      }
      assert_true(result is None)
    }
    assert_eq(multi.rooms.length(), 1)
    assert_eq(multi.revision, 0L)
    assert_eq(multi.default_room.name, "moonplay")
    assert_true(multi.default_room.timeline.state == Playing)
    assert_true(multi.default_room.configured.is_empty())
    assert_true(multi.player("live") is Some(_))
    assert_eq(p.tracker.bytes, queued)
    assert_eq(p.generation, 0)
    assert_eq(p.volume, 100)
    assert_false(p.muted)
    assert_true(p.out.try_get() is Some(Audio(_, _, _)))
    assert_true(p.out.try_get() is None)
    @fs.rmdir(path)
    let (rev, _) = multi.change(
      Transport("default"),
      { "command": "mute" },
      Some(0L),
      group,
    )
    assert_eq(rev, 1L)
    assert_true(p.muted)
    assert_eq(store.load(None, 0L).default_room.group_mute, Some(true))
  }
}

///|
async test "stable lock excludes another writer across multiple atomic replacements" {
  let dir = @fs.tmpdir(prefix="moonplay-locked")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  {
    let store = StateStore::open(path, None, None)
    defer store.close()
    let m = store.load(None, 0L)
    for i in 1..<4 {
      m.revision = i.to_int64()
      store.save(m, 0L)
      let second = Some(StateStore::open(path, None, None)) catch { _ => None }
      if second is Some(other) {
        other.close()
      }
      assert_true(second is None)
    }
  }
  let store = StateStore::open(path, None, None)
  defer store.close()
  assert_eq(store.load(None, 0L).revision, 3L)
}

///|
async test "offline writer cannot invalidate a committed volume or another player's queue" {
  let dir = @fs.tmpdir(prefix="moonplay-closed")
  defer @fs.rmdir(dir, recursive=true)
  let store = StateStore::open(dir + "/rooms.json", None, None)
  defer store.close()
  let multi = store.load(None, @transport.now_us())
  let room = multi.default_room
  let a = Player::new({ id: "a", name: "A", capacity: 0, format: test_pcm(), })
  let b = Player::new({ id: "b", name: "B", capacity: 0, format: test_pcm(), })
  room.players["a"] = a
  room.players["b"] = b
  a.out.close()
  @async.with_task_group() <| group => {
    let (revision, _) = multi.change(
      Transport("default"),
      { "command": "volume", "volume": 40 },
      Some(0L),
      group,
    )
    assert_eq(revision, 1L)
    assert_true(a.closed)
    assert_false(b.closed)
    assert_eq(b.volume, 40)
    assert_true(b.out.try_get() is Some(Text(_)))
  }
  let recovered = store.load(None, 0L)
  assert_eq(recovered.revision, multi.revision)
  assert_eq(recovered.default_room.group_volume, Some(40))
}

///|
async test "reject a foreign file created while the server is running" {
  let dir = @fs.tmpdir(prefix="moonplay-edited")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  let store = StateStore::open(path, None, None)
  defer store.close()
  let multi = store.load(None, @transport.now_us())
  @fs.write_file(path, "unrelated")
  assert_true((Some(store.save(multi, 0L)) catch { _ => None }) is None)
  assert_eq(@fs.read_file(path).text(), "unrelated")
  @fs.remove(path)
  store.save(multi, 0L)
  @fs.write_file(path, "edited by another process")
  assert_true((Some(store.save(multi, 0L)) catch { _ => None }) is None)
  assert_eq(@fs.read_file(path).text(), "edited by another process")
  assert_eq(@fs.readdir(dir).length(), 2)
}
