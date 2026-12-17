///|
test "integrated loudness tracks a -23 dBFS 997 Hz stereo sine across rates" {
  for rate in [32000, 44100, 48000] {
    let meter = @dsp.Meter::new(rate)
    let samples = Array::makei(2 * rate, i => {
      (@math.sin(
        2.0 * @math.PI * 997.0 * (i / 2).to_double() / rate.to_double(),
      ) *
      8388608.0 *
      @math.pow(10.0, -23.0 / 20.0)).to_int()
    })
    meter.push(samples[:802])
    meter.push(samples[802:])
    let value = meter.finish()
    assert_true((value.integrated_lufs + 23.0).abs() < 0.25)
    assert_true((value.true_peak_db + 23.0).abs() < 0.15)
    assert_true((value.gain_db - 5.0).abs() < 0.25)
  }
}

///|
test "gates silence, detects intersample peaks and caps gain at -1 dBTP" {
  let meter = @dsp.Meter::new(48000)
  meter.push(Array::make(96000, 0))
  let quiet = meter.finish()
  assert_true((quiet.integrated_lufs + 70.0).abs() < 0.01)
  assert_eq(quiet.gain_db, 0.0)
  let high = @dsp.Meter::new(48000)
  let tone = Array::makei(96000, i => {
    if i / 4 % 2 == 0 {
      5931641
    } else {
      -5931641
    }
  })
  high.push(Array::make(96000, 0))
  high.push(tone)
  let value = high.finish()
  assert_true(value.true_peak_db > -0.5)
  assert_true(value.gain_db + value.true_peak_db <= -1.0)
  let burst = @dsp.Meter::new(48000)
  burst.push(tone[:80])
  burst.push(Array::make(96000, 0))
  let transient = burst.finish()
  assert_true((transient.true_peak_db + transient.gain_db + 1.0).abs() < 0.01)
}
