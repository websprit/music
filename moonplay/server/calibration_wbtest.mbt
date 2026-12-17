///|
fn mic_wav(offsets : Array[Int32], rate : Int32) -> Bytes raise {
  let format : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: rate,
    channels: 1,
    bit_depth: 16,
  }
  let data = Array::make(rate * 5, 0)
  let wave = probe_samples(rate)
  for slot, offset in offsets {
    for i, s in wave {
      data[offset + i] = (s * (if slot == 1 { -14000.0 } else { 10000.0 }))
        .round()
        .to_int()
    }
  }
  let b = @buffer.Buffer()
  b.write_bytesview(format.wav_header((data.length() * 2).to_int64()))
  for sample in data {
    b.write_byte(sample.to_byte())
    b.write_byte((sample >> 8).to_byte())
  }
  b.to_bytes()
}

///|
async test "correlating a 96 kHz sweep gives pending audio work multiple turns" {
  let rate = 96000
  let sweep = probe_samples(rate)
  let signal = Array::make(rate * 2, 0.0)
  let pos = rate * 7 / 10
  for i, sample in sweep {
    signal[pos + i] = sample
  }
  let mut turns = 0
  let mut at_peak = 0
  @async.with_task_group() <| group => {
    group.spawn_bg(() => {
      for _ in 0..<12 {
        @async.pause()
        turns += 1
      }
    })
    let hit = arrival(signal, sweep, rate, rate * 9 / 10, rate * 86 / 100)
    at_peak = turns
    assert_true((hit.sample - pos.to_double()).abs() < 1.0)
  }
  assert_eq(at_peak, 12)
}

///|
async test "disconnect while processing the recording invalidates the measurement" {
  let room = test_room()
  for id in ["a", "b"] {
    room.players[id] = Player::new({
      id,
      name: id,
      capacity: 0,
      format: test_pcm(),
    })
  }
  let plan = room.plan()
  let samples = mic_wav([38400, 96922, 153716], 48000)
  @async.with_task_group() <| group => {
    group.spawn_bg(() => {
      @async.pause()
      let p = room.players.get("b").unwrap()
      p.session.changes += 1
    })
    let result = Some(plan.analyze(room, samples)) catch {
      StaleCalibration => None
      err => raise err
    }
    assert_true(result is None)
  }
}

///|
async test "dual anchors compensate clock drift and inversion and reject missing probes" {
  let room = test_room()
  for id in ["a", "b"] {
    room.players[id] = Player::new({
      id,
      name: id,
      capacity: 0,
      format: test_pcm(),
    })
  }
  let plan = room.plan()
  let measurement = plan.analyze(room, mic_wav([38400, 96922, 153716], 48000))
  assert_true(measurement.report is { "quality_passed": true, .. })
  assert_true((measurement.suggestions[1] - 18000).abs() < 40)
  let other = plan.analyze(room, mic_wav([35280, 88994, 141120], 44100))
  assert_true((other.suggestions[1] - 18000).abs() < 40)
  let scheduled = plan.analyze(room, mic_wav([63360, 121824, 178560], 48000))
  assert_true((scheduled.suggestions[1] - 18000).abs() < 40)
  assert_true(
    (Some(plan.analyze(room, mic_wav([], 48000))) catch { _ => None }) is None,
  )
  assert_true(
    (Some(plan.analyze(room, mic_wav([38400, 153600], 48000))) catch {
      _ => None
    })
    is None,
  )
  assert_true((Some(plan.analyze(room, b"RIFF")) catch { _ => None }) is None)
}

///|
test "a measurement cannot follow a reused id, a focus switch or a membership change" {
  let room = test_room()
  fn speaker(id : String) -> Player {
    Player::new({ id, name: id, capacity: 0, format: test_pcm(), })
  }
  room.players["a"] = speaker("a")
  room.players["b"] = speaker("b")
  let old = room.plan()
  assert_true(old.valid(room))
  room.players["a"] = speaker("a")
  assert_false(old.valid(room))
  let fresh = room.plan()
  let p = room.players.get("a").unwrap()
  p.update_state(
    { kind: "client/state", payload: { "available": false }, },
    now=1L,
  )
  p.update_state(
    { kind: "client/state", payload: { "available": true }, },
    now=2L,
  )
  assert_false(fresh.valid(room))
  let final_plan = room.plan()
  room.players["c"] = speaker("c")
  assert_false(final_plan.valid(room))
}
