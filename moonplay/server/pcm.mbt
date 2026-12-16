///|
/// Shared internal format for WAV and generated data, signed 24-bit samples
/// in Int, interleaved by channel. Match audio/resample.rs rounding exactly.
fn encode_pcm(samples : ArrayView[Int32], bits : Int32) -> Bytes {
  let wire = @buffer.Buffer(capacity=samples.length() * (bits / 8))
  for s in samples {
    let value = s.clamp(min=-8388608, max=8388607)
    if bits == 16 {
      let rounded = (value + 128).min(8388607)
      wire.write_byte((rounded >> 8).to_byte())
      wire.write_byte((rounded >> 16).to_byte())
    } else {
      wire.write_byte(value.to_byte())
      wire.write_byte((value >> 8).to_byte())
      wire.write_byte((value >> 16).to_byte())
    }
  }
  wire.to_bytes()
}

///|
fn round_sample(x : Double) -> Int32 {
  let rounded = if x < 0.0 { -(-x).round() } else { x.round() }
  rounded.clamp(min=-8388608.0, max=8388607.0).to_int()
}

///|
/// Use both speakers for the center channel and omit LFE in the 5.1 layout.
fn stereo(input : Array[Int32], channels : Int32) -> Array[Int32] {
  if channels == 2 {
    return input
  }
  let scale = 0.7071067811865476
  Array::makei(input.length() / channels * 2, i => {
    let base = i / 2 * channels
    let side = i % 2
    if channels == 1 {
      input[base]
    } else if channels == 6 {
      round_sample(
        (
          input[base + side].to_double() +
          scale * input[base + 2].to_double() +
          scale * input[base + 4 + side].to_double()
        ) /
        (1.0 + scale * 2.0),
      )
    } else {
      let mut v = input[base + side].to_double()
      let mut weight = 1.0
      for j = 2; j < channels; j = j + 2 {
        let channel = if j + 1 == channels { j } else { j + side }
        v += scale * input[base + channel].to_double()
        weight += scale
      }
      round_sample(v / weight)
    }
  })
}
