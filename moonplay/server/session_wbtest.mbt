///|
fn test_pcm() -> @core.AudioFormat {
  { codec: "pcm", channels: 2, sample_rate: 48000, bit_depth: 24, }
}

///|
fn test_room() -> Room {
  let room = Room::new("default", "moonplay", 0L, None)
  { ..room, timeline: Timeline::new(48000, 480000L), encoder: None, }
}

///|
test "negotiation picks source rate, respects first Opus preference and handles absence of libopus" {
  let pcm = test_pcm()
  let cd : @core.AudioFormat = { ..pcm, sample_rate: 44100, bit_depth: 16, }
  let formats : Array[Json] = [Json(@core.opus_format()), Json(pcm), Json(cd)]
  let hello : @core.Message = {
    kind: "client/hello",
    payload: {
      "version": 1,
      "client_id": "a",
      "name": "room",
      "supported_roles": ["player@v1"],
      "player_support": { "supported_formats": Json::array(formats) },
    },
  }
  assert_true(parse_hello(hello, 44100, false).format == cd)
  assert_true(parse_hello(hello, 48000, false).format == pcm)
  assert_true(parse_hello(hello, 44100, true).format == @core.opus_format())
  hello.payload["player@v1_support"] = {
    "supported_formats": Json::array(formats),
    "buffer_capacity": 100,
  }
  assert_true(
    (Some(parse_hello(hello, 48000, true)) catch { _ => None }) is None,
  )
  hello.payload["player@v1_support"] = {
    "supported_formats": Json::array(formats),
  }
  hello.payload["version"] = 2
  assert_true(
    (Some(parse_hello(hello, 48000, true)) catch { _ => None }) is None,
  )
}

///|
test "capacity is released at the end of a chunk, byte and time limits are independent" {
  let tracker = BufferTracker::new(1000)
  assert_true(tracker.fits(0L, 600, 20000L))
  tracker.register(100000L, 600, 20000L)
  assert_false(tracker.fits(0L, 500, 20000L))
  assert_false(tracker.fits(0L, 1, 30000000L))
  assert_true(tracker.fits(0L, 400, 20000L))
  tracker.register(120000L, 400, 20000L)
  assert_false(tracker.fits(99999L, 1, 1L))
  assert_true(tracker.fits(100000L, 600, 20000L))
  assert_eq(tracker.bytes, 400)
  assert_eq(tracker.duration_us, 20000L)
}

///|
test "full queue never reserves phantom capacity and cannot stop a healthy player" {
  let r = test_room()
  let hello : Hello = {
    id: "slow",
    name: "slow",
    format: test_pcm(),
    capacity: 0,
  }
  let slow = Player::new(hello)
  let healthy = Player::new({ ..hello, id: "fast", })
  r.players["slow"] = slow
  r.players["fast"] = healthy
  for _ in 0..<100 {
    assert_true(slow.out.try_put(Text("full")))
  }
  let pcm = Array::make(1920, 10)
  for i in 0..<151 {
    let t = i.to_int64() * 20000L
    r.publish(t, t + 600000L, pcm)
    assert_true(healthy.out.try_get() is Some(Audio(_, _, _)))
  }
  assert_true(slow.closed)
  assert_eq(slow.tracker.bytes, 0)
  assert_false(healthy.closed)
  assert_eq(healthy.drops, 0)
}

///|
test "UGSY timeouts start after a real request, only affect that session, and ignore reflections" {
  let r = test_room()
  let hello : Hello = {
    id: "dev",
    name: "dev",
    format: test_pcm(),
    capacity: 0,
  }
  let player = Player::new(hello)
  r.players[hello.id] = player
  r.expire(9000000L)
  assert_false(player.closed)
  let req : @core.SyncPacket = {
    flags: @core.HEARTBEAT,
    device_hash: player.hash,
    seq: 123U,
    t1_us: 1234L,
    t2_us: 0L,
    t3_us: 0L,
  }
  let reply = r.accept_probe(req.encode(), 9999999L).unwrap()
  assert_true(reply.is_response())
  assert_eq(reply.t2_us, 9999999L)
  assert_true(r.accept_probe(reply.encode(), 12000000L) is None)
  assert_true(r.accept_probe(b"x", 12000000L) is None)
  r.expire(12999999L)
  assert_false(player.closed)
  r.expire(13000000L)
  assert_true(player.closed)
  let fresh = Player::new(hello)
  r.players[hello.id] = fresh
  r.expire(50000000L)
  assert_false(fresh.closed)
}

///|
test "external source pauses delivery until the speaker becomes available" {
  let p = Player::new({ id: "p", name: "p", format: test_pcm(), capacity: 0, })
  let msg : @core.Message = {
    kind: "client/state",
    payload: { "player": { "state": "external_source" } },
  }
  p.update_state(msg)
  assert_false(p.available)
  msg.payload["player"] = {
    "state": "synchronizing",
    "volume": 0,
    "muted": false,
  }
  p.update_state(msg)
  assert_true(p.available)
  assert_eq(p.volume, 0)
  msg.payload["available"] = false
  p.update_state(msg)
  assert_false(p.available)
}

///|
test "late joiner with two chunks of RAM follows the same timeline without gaps" {
  let room = test_room()
  let hello : Hello = {
    id: "fast",
    name: "fast",
    format: test_pcm(),
    capacity: 0,
  }
  let large = Player::new(hello)
  let small = Player::new({ ..hello, id: "small", capacity: 2 * (5760 + 9), })
  room.players["fast"] = large
  let mut delivered = 0
  let pcm = Array::make(1920, 20)
  for i in 0..<130 {
    let now = i.to_int64() * 20000L
    if i == 10 {
      room.players["small"] = small
    }
    room.publish(now, now + 600000L, pcm)
    assert_true(
      large.out.try_get() is Some(Audio(_, t, _)) && t == now + 600000L,
    )
    while small.out.try_get() is Some(Audio(wire, t, _)) {
      assert_eq(wire.length(), 5769)
      assert_eq(t, 800000L + delivered.to_int64() * 20000L)
      assert_true(t > now)
      delivered += 1
    }
    assert_true(small.tracker.bytes <= small.tracker.capacity)
    assert_true(small.waiting.length() <= 30)
  }
  assert_eq(small.drops, 0)
  assert_eq(delivered, 91)
}

///|
test "high-rate FLAC prefers the nearest integer downsample and snapshot reports device capabilities" {
  let base : @core.AudioFormat = { ..test_pcm(), codec: "flac", }
  let high : @core.AudioFormat = { ..base, sample_rate: 96000, }
  let hello : @core.Message = {
    kind: "client/hello",
    payload: {
      "version": 1,
      "client_id": "study",
      "name": "书房",
      "supported_roles": ["player@v1"],
      "player@v1_support": {
        "supported_formats": [Json(base), Json(high)],
        "buffer_capacity": 65536,
      },
    },
  }
  let device = parse_hello(hello, 192000, false)
  assert_true(device.format == high)
  let room = test_room()
  room.players[device.id] = Player::new(device)
  assert_true(
    room.speaker_snapshot()
    is {
      "study": {
        "id": "study",
        "group_id": "default",
        "name": "书房",
        "roles": ["player@v1"],
        "codec": "flac",
        "channel_role": "stereo",
        "buffer_capacity_bytes": 65536,
        ..
      },
      ..
    },
  )
}

///|
test "advance one receiver by 760 ms without changing another receiver's timeline or filling its queue" {
  let room = test_room()
  let hello : Hello = {
    id: "large",
    name: "large",
    format: test_pcm(),
    capacity: 65536,
  }
  let slow = Player::new(hello)
  let regular = Player::new({ ..hello, id: "normal", })
  room.players["large"] = slow
  room.players["normal"] = regular
  let state : @core.Message = {
    kind: "client/state",
    payload: {
      "player": { "acoustic_delay_us": 60000, "audio_latency_us": 700000 },
    },
  }
  slow.update_state(state)
  assert_eq(room.prepare_ahead(), 760000L)
  let packet = Bytes::make(5769, 1)
  let mut sent = 0
  for tick in 0..<140 {
    let now = tick.to_int64() * 20000L
    let pts = now + LEAD_US + room.timeline.ahead
    slow.enqueue(now, pts, packet)
    regular.enqueue(now, pts, packet)
    while regular.out.try_get() is Some(Audio(_, t, _)) {
      assert_eq(t, 1360000L + sent.to_int64() * 20000L)
      assert_true(t - now <= LEAD_US && t > now)
      sent += 1
    }
    while slow.out.try_get() is Some(Audio(_, t, _)) {
      assert_true(t > now + slow.advance_us() && t - now <= 1360000L)
    }
    assert_true(regular.tracker.bytes <= 65536 && slow.tracker.bytes <= 65536)
  }
  assert_true(sent > 70)
  assert_eq(regular.drops + slow.drops, 0)
  state.payload["player"] = {
    "acoustic_delay_us": -1,
    "audio_latency_us": 5000001,
  }
  slow.update_state(state)
  assert_eq(slow.advance_us(), 760000L)
  state.payload["player"] = { "acoustic_delay_us": 0, "audio_latency_us": 0 }
  slow.update_state(state)
  assert_eq(slow.advance_us(), 0L)
  assert_eq(room.prepare_ahead(), 760000L)
  room.apply(Pause, 3000000L)
  assert_eq(room.prepare_ahead(), 0L)
}
