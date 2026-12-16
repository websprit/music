// Copyright 2026 Contributors to the original C++ client (revision 6f5da13)
// SPDX-License-Identifier: Apache-2.0
// Regression cases adapted from tests/test_audio_drift_controller.cpp.

///|
test "controller keeps the C++ deadband, update cadence, slew limits and sign" {
  let d = Drift::new()
  assert_eq(d.update(1000L, 0L), 0.0)
  assert_eq(d.update(1000L, 249999L), 0.0)
  assert_true((d.update(1000L, 250000L) + 2.25).abs() < 0.00001)
  for direction in [-1L, 1L] {
    let ctrl = Drift::new()
    ignore(ctrl.update(0L, 0L))
    assert_eq(ctrl.update(direction * 50L, 250000L), 0.0)
    assert_eq(
      ctrl.update(direction * 100000L, 500000L),
      -direction.to_double() * 10.0,
    )
    for i in 3..<110 {
      ignore(ctrl.update(direction * 100000L, i.to_int64() * 250000L))
    }
    assert_eq(ctrl.ppm, -direction.to_double() * 500.0)
  }
}

///|
test "ten virtual minutes of opposite DAC drift stay within 500 us at the end" {
  let simulate = (ppm : Double) => {
    let ctrl = Drift::new()
    let mut error = 0.0
    ignore(ctrl.update(0L, 0L))
    for i in 1..<2401 {
      error += (ppm + ctrl.ppm) * 0.25
      ignore(ctrl.update(error.to_int64(), i.to_int64() * 250000L))
    }
    error
  }
  let skew = simulate(40.0) - simulate(-35.0)
  assert_true(skew.abs() < 500.0)
}

///|
test "zero correction preserves signed stereo exactly through arbitrary packet splits and drain" {
  for width in [2, 3] {
    let src = Asrc::new()
    let stride = 2 * width
    let raw = Bytes::makei(960 * stride, i => (i * 29 + 127).to_byte())
    let first = src.process(raw[:8 * stride], width, 0.0)
    assert_true(first.is_empty())
    let second = src.process(raw[8 * stride:901 * stride], width, 0.0)
    let third = src.process(raw[901 * stride:], width, 0.0)
    assert_eq(src.retained(), 16L)
    let tail = src.drain(width, 0.0)
    assert_eq(tail.length(), 16 * stride)
    assert_eq(first + second + third + tail, raw)
    assert_eq(src.retained(), 0L)
  }
}

///|
test "ASRC preserves DC while changing output length in both directions" {
  let input = Bytes::makei(960 * 4, i => {
    [b'\xff', b'\x7f', b'\x00', b'\x80'][i % 4]
  })
  for ppm in [-500.0, 500.0] {
    let src = Asrc::new()
    let mut frames = 0
    for tick in 0..<100 {
      let converted = src.process(input, 2, ppm)
      frames += converted.length() / 4
      if tick > 0 {
        for i in 0..<converted.length() {
          assert_eq(converted[i], input[i % 4])
        }
      }
    }
    frames += src.drain(2, ppm).length() / 4
    let expected = 96000.0 / (1.0 + ppm / 1000000.0)
    assert_true((frames.to_double() - expected).abs() <= 1.0)
  }
}

///|
test "nonzero drift produces the same samples across a packet boundary" {
  let input = Bytes::makei(1920 * 6, i => (i * 23 + 17).to_byte())
  for ppm in [-325.0, 210.0] {
    let a = Asrc::new()
    let b = Asrc::new()
    let whole = a.process(input, 3, ppm) + a.drain(3, ppm)
    let split = b.process(input[:5280], 3, ppm) +
      b.process(input[5280:], 3, ppm) +
      b.drain(3, ppm)
    assert_eq(whole, split)
  }
}

///|
test "DAC priming, endpoint error, discontinuities and clear operate only on playout sinks" {
  let fmt : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
  }
  let a = Adaptive::new(fmt)
  let pcm = Bytes::make(3840, 0x33)
  let output = a.render(pcm, 25000L, None, 10L)
  assert_eq(output.length(), (1200 + 944) * 4)
  assert_true(output[:4800] == Bytes::make(4800, 0))
  ignore(a.render(pcm, 25000L, Some(1184), 20000L))
  ignore(a.render(pcm, 25000L, Some(1136), 270000L))
  assert_true(a.drift.ppm < 0.0)
  let truncated = a.render(pcm, 25000L, Some(1680), 290000L)
  assert_eq(a.discontinuities, 1)
  assert_eq(a.drift.ppm, 0.0)
  assert_eq(truncated.length(), (960 - 480 - 16) * 4)
  let recovered = a.render(pcm, 25000L, Some(0), 310000L)
  assert_eq(a.discontinuities, 2)
  assert_eq(recovered, output)
  let mut flushed = 0
  let p = Player::new(playout={
    lead_us: 25000L,
    queued_frames: () => None,
    flush: () => flushed += 1,
  })
  p.adaptive = Some(a)
  p.clear()
  assert_eq(flushed, 1)
  assert_true(p.adaptive is None)
  assert_true(p.playout is Some(_))
  assert_true(Player::new().playout is None)
}
