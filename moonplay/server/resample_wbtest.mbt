///|
test "Rust PCM rounding is saturating and rounds halfway towards positive infinity" {
  let samples = [
    -8388609, -8388608, -129, -128, -127, 0, 127, 128, 129, 8388607, 8388608,
  ]
  assert_eq(
    encode_pcm(samples, 16),
    b"\x00\x80\x00\x80\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x01\x00\xff\x7f\xff\x7f",
  )
  assert_eq(
    encode_pcm([0x123456, -1, -8388608, 8388607], 24),
    b"\x56\x34\x12\xff\xff\xff\x00\x00\x80\xff\xff\x7f",
  )
}

///|
test "mono and normalized 5.1 stereo conversion" {
  assert_eq(stereo([-150000, 150000], 1), [-150000, -150000, 150000, 150000])
  assert_eq(stereo([0, 0, 0, 8388607, 0, 0], 6), [0, 0])
  assert_eq(stereo([500000, 500000, 500000, 0, 500000, 500000], 6), [
    500000, 500000,
  ])
  assert_eq(stereo([0, 0, 0, 0, 100000, 0], 6), [29289, 0])
}

///|
test "44100 to 48000 retains phase across short fragments and 1000 full ticks" {
  let a = Resampler::new(44100, 48000, 1)
  let b = Resampler::new(44100, 48000, 1)
  let input = Array::makei(882, i => 200 * i - 50000)
  let out = a.process(input)
  let first = b.process(input[:13].to_owned())
  let second = b.process(input[13:].to_owned())
  assert_eq(out.length(), 960)
  assert_eq(first + second, out)
  assert_eq(out[0], -50000)
  for _ in 1..<1000 {
    assert_eq(a.process(input).length(), 960)
  }
  assert_eq(a.phase, 0)
  assert_eq(a.index, 0)
}

///|
test "FIR impulse delay agrees with the 363 us timestamp correction" {
  let r = Resampler::new(44100, 48000, 1)
  assert_eq(r.delay_us(), 363L)
  let input = Array::make(882, 0)
  input[200] = 4000000
  let out = r.process(input)
  let mut peak = 0
  for i, v in out {
    if v > out[peak] {
      peak = i
    }
  }
  let measured = peak.to_double() * 1000000.0 / 48000.0 -
    200.0 * 1000000.0 / 44100.0
  assert_true((measured - r.delay_us().to_double()).abs() < 25.0)
  let same = Resampler::new(44100, 44100, 1)
  assert_eq(same.delay_us(), 0L)
  assert_eq(same.process(input), input)
}

///|
test "15 kHz passband retains 65 dB SNR across chunk boundaries" {
  let r = Resampler::new(44100, 48000, 1)
  let mut signal = 0.0
  let mut noise = 0.0
  for tick in 0..<6 {
    let input = Array::makei(882, i => {
      round_sample(
        4000000.0 *
        @math.sin(
          2.0 * @math.PI * 15000.0 * (i + tick * 882).to_double() / 44100.0,
        ),
      )
    })
    let out = r.process(input)
    if tick == 0 {
      continue
    }
    for i, sample in out {
      let time = (i + tick * 960).to_double() / 48000.0 - 16.0 / 44100.0
      let expected = 4000000.0 * @math.sin(2.0 * @math.PI * 15000.0 * time)
      let delta = sample.to_double() - expected
      signal += expected * expected
      noise += delta * delta
    }
  }
  assert_true(signal > 3162277.66 * noise)
}

///|
test "downsampling 48 to 32 kHz attenuates a 22 kHz tone by at least 50 dB" {
  let r = Resampler::new(48000, 32000, 1)
  let input = Array::makei(3840, i => {
    round_sample(
      4000000.0 * @math.sin(2.0 * @math.PI * 22000.0 * i.to_double() / 48000.0),
    )
  })
  let out = r.process(input)
  assert_eq(out.length(), 2560)
  let mut power = 0.0
  for sample in out[64:2496] {
    power += sample.to_double() * sample.to_double()
  }
  assert_true(power / 2432.0 < 80000000.0)
}
