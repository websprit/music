///|
test "UGSY golden vector shared with the Rust sender and C++ receiver" {
  let packet : @core.SyncPacket = {
    flags: @core.RESPONSE | @core.HEARTBEAT,
    device_hash: 0x12345678U,
    seq: 42U,
    t1_us: 1000000L,
    t2_us: 5000100L,
    t3_us: 5000150L,
  }
  let golden = b"UGSY\x00\x01\x00\x03\x12\x34\x56\x78\x00\x00\x00\x2a\x00\x00\x00\x00\x00\x0f\x42\x40\x00\x00\x00\x00\x00\x4c\x4b\xa4\x00\x00\x00\x00\x00\x4c\x4b\xd6"
  assert_eq(packet.encode(), golden)
  assert_true(@core.SyncPacket::decode(golden) == packet)
  assert_true(@core.SyncPacket::decode(golden + b"x") == packet)
  assert_true(
    (Ok(@core.SyncPacket::decode(golden[:39])) catch { err => Err(err) })
    is Err(@core.ShortPacket(39)),
  )
  assert_true(
    (Ok(@core.SyncPacket::decode(Bytes::make(40, 0))) catch { err => Err(err) })
    is Err(@core.InvalidMagic),
  )
  let version2 = b"UGSY\x00\x02" + Bytes::make(34, 0)
  assert_true(
    (Ok(@core.SyncPacket::decode(version2)) catch { err => Err(err) })
    is Err(@core.UnsupportedVersion(2)),
  )
  assert_eq(@core.device_hash("foobar"), 0xbf9cf968U)
  assert_eq(@core.device_hash(""), 0x811c9dc5U)
}

///|
test "audio frame is a 9-byte signed big-endian header followed by unmodified payload" {
  let wire = b"\x04\xff\xff\xff\xff\xff\xff\xff\xfe\x01\x03\x00"
  let frame = @core.Frame::decode(wire)
  assert_eq(frame.kind, @core.AUDIO_CHUNK)
  assert_eq(frame.timestamp_us, -2L)
  assert_eq(frame.payload.to_owned(), b"\x01\x03\x00")
  assert_eq(frame.encode(), wire)
  assert_true(
    (Ok(@core.Frame::decode(wire[:8])) catch { err => Err(err) })
    is Err(@core.ShortFrame(8)),
  )
  for t in [-9223372036854775808L, 0L, 9223372036854775807L] {
    let other : @core.Frame = { kind: 255, timestamp_us: t, payload: b"", }
    let decoded = @core.Frame::decode(other.encode())
    assert_eq(decoded.timestamp_us, t)
    assert_eq(decoded.kind, b'\xff')
    assert_eq(decoded.payload.length(), 0)
  }
}

///|
test "PCM rejects empty and incomplete interleaved frames" {
  let stereo : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 24,
  }
  assert_eq(stereo.pcm_frames(Bytes::make(5760, 0)), 960)
  assert_true(
    (Ok(stereo.pcm_frames(b"")) catch { err => Err(err) })
    is Err(@core.InvalidPcm),
  )
  assert_true(
    (Ok(stereo.pcm_frames(b"12345")) catch { err => Err(err) })
    is Err(@core.InvalidPcm),
  )
  let opus : @core.AudioFormat = { ..stereo, codec: "opus", }
  assert_false(opus.is_pcm())
}

///|
test "cumulative time stays exact for long tracks and saturates at signed limits" {
  assert_eq(@core.timeline_offset_us(10000000000000L, 192000), 52083333333333L)
  assert_eq(@core.timeline_offset_us(960L, 48000), 20000L)
  assert_eq(@core.timeline_offset_us(44100L, 44100), 1000000L)
  assert_eq(@core.timeline_offset_us(-1024L, 44100), -23219L)
  assert_eq(@core.timeline_offset_us(123456L, 0), 0L)
  assert_eq(
    @core.timeline_offset_us(9223372036854775807L, 1),
    9223372036854775807L,
  )
  assert_eq(
    @core.timeline_offset_us(-9223372036854775808L, 1),
    -9223372036854775808L,
  )
}

///|
test "JSON timestamps survive a round trip beyond the 53-bit double mantissa" {
  for n in [9007199254740993L, -9223372036854775808L, 9223372036854775807L, 0L] {
    let msg : @core.Message = {
      kind: "client/time",
      payload: { "client_transmitted": @core.time_number(n) },
    }
    assert_true(msg.encode().contains("\"client_transmitted\":\{n}"))
    assert_eq(@core.Message::decode(msg.encode()).time("client_transmitted"), n)
  }
  for invalid in ["\"3\"", "null", "1.5", "9223372036854775808", "1e3"] {
    let msg = @core.Message::decode(
      "{\"type\":\"client/time\",\"payload\":{\"value\":\{invalid}}}",
    )
    assert_true((Ok(msg.time("value")) catch { err => Err(err) }) is Err(_))
  }
}

///|
test "control messages preserve omitted fields, null, false and zero" {
  let text =
    #|{"type":"client/state","payload":{"a":null,"available":false,"volume":0}}
  let msg = @core.Message::decode(text)
  let again = @core.Message::decode(msg.encode())
  assert_true(again.payload.get("a") is Some(Null))
  assert_true(again.payload.get("b") is None)
  assert_true(again.payload.get("available") is Some(False))
  assert_true(again.payload.get("volume") is Some(0))
  assert_true(
    (Ok(@core.Message::decode("{}")) catch { err => Err(err) }) is Err(_),
  )
  assert_eq(@core.normalize_channel_role(" LeFT "), Some("left"))
  assert_eq(@core.normalize_channel_role("null"), None)
}

///|
test "timestamps made directly from JSON numbers must be safe integers" {
  let msg : @core.Message = { kind: "server/time", payload: { "time": 12 }, }
  assert_eq(msg.time("time"), 12L)
  msg.payload["time"] = Json::number(1.5)
  assert_true((Some(msg.time("time")) catch { _ => None }) is None)
  msg.payload["time"] = Json::number(9007199254740992.0)
  assert_true((Some(msg.time("time")) catch { _ => None }) is None)
}

///|
test "player commands validate ranges, types and parameter names" {
  let valid : Array[@core.PlayerCommand] = [
    Volume(0),
    Volume(100),
    AcousticDelay(0),
    AcousticDelay(5000000),
    Mute(false),
    Mute(true),
    ChannelRole("mono"),
    ChannelRole("right"),
  ]
  for cmd in valid {
    assert_true(@core.PlayerCommand::decode(cmd.encode()) == cmd)
  }
  let invalid : Array[Json] = [
    { "command": "volume", "volume": -1 },
    { "command": "volume", "volume": 101 },
    { "command": "volume", "volume": 12.1 },
    { "command": "volume", "volume": 4294967296 },
    { "command": "set_acoustic_delay", "acoustic_delay_us": -1 },
    { "command": "set_acoustic_delay", "acoustic_delay_us": 5000001 },
    { "command": "set_acoustic_delay", "audio_latency_us": 1 },
    { "command": "mute", "mute": 1 },
    { "command": "mute", "muted": true },
    { "command": "mute", "mute": false, "volume": 0 },
    { "command": "set_channel_role", "channel_role": "surround" },
    { "command": "volume", "volume": null },
  ]
  for msg in invalid {
    assert_true(
      (Some(@core.PlayerCommand::decode(msg)) catch { _ => None }) is None,
    )
  }
}

///|
test "WAV header uses LE lengths, byte rate, frame alignment and 32-bit boundaries" {
  let f : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 24,
  }
  let h = f.wav_header(5760L)
  assert_true(h is [b'R', b'I', b'F', b'F', u32le(5796), ..])
  assert_true(
    h[20:]
    is [
      u16le(1),
      u16le(2),
      u32le(48000),
      u32le(288000),
      u16le(6),
      u16le(24),
      b'd',
      b'a',
      b't',
      b'a',
      u32le(5760),
    ],
  )
  for n in [1L, -6L, 4294967298L] {
    assert_true((Some(f.wav_header(n)) catch { _ => None }) is None)
  }
}
