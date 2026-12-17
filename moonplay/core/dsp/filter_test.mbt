///|
test "DSP bypass is exact, gain and ReplayGain are additive in dB and limiter links stereo channels" {
  let pcm = [-8388608, 8388607, 0, 1, -24, -12]
  assert_eq(@dsp.Processor::new({}, 48000).process(pcm), pcm)
  let gain = @dsp.Processor::new(
    { "gain_db": -6, "loudness_normalization": true, "limiter_enabled": false },
    48000,
  )
  assert_eq(gain.process(pcm, gain_db=6.0), pcm)
  let limited = @dsp.Processor::new({ "gain_db": 12 }, 48000).process([
    8000000, 4000000,
  ])
  assert_true(limited[0] <= 8262775 && limited[0] > 8200000)
  assert_true((limited[0] - 2 * limited[1]).abs() <= 1)
}

///|
test "room filters preserve channel independence, carry history and reject invalid profiles" {
  let imported = @dsp.parse_rew(
    "Preamp: -2.0 dB\nFilter 1: ON PK Fc 120 Hz Gain -7.0 dB Q 1.25\nFilter 2: OFF PK Fc 500 Hz Gain 3.0 dB Q 1.0",
  )
  let p = @dsp.Processor::new(imported, 48000, room_eq=true)
  let first = p.process([4000000, 0])
  assert_eq(first[1], 0)
  let tail = p.process(Array::make(512, 0))
  assert_true(tail[0] != 0)
  for i in 0..<256 {
    assert_eq(tail[i * 2 + 1], 0)
  }
  let bad : Array[Json] = [
    { "gain_db": 13 },
    { "crossfade_ms": 10001 },
    { "eq": { "low_db": -13 } },
    { "peq_bands": [{ "freq_hz": 100, "q": 0 }] },
    { "unknown": true },
  ]
  for spec in bad {
    assert_true(
      (Some(@dsp.Processor::new(spec, 48000)) catch { _ => None }) is None,
    )
  }
}
