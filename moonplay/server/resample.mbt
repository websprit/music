///|
/// Port of the Rust sender's src/audio/resample.rs. A 32-tap causal
/// Blackman-Harris windowed sinc, with 256 interpolated fractional phases.
priv struct Resampler {
  source_rate : Int32
  target_rate : Int32
  channels : Int32
  bank : Array[Array[Double]]
  history : Array[Int32]
  mut phase : Int32
  mut index : Int32
  mut primed : Bool
}

///|
fn Resampler::new(
  source_rate : Int32,
  target_rate : Int32,
  channels : Int32,
) -> Resampler {
  let cutoff = 0.92 *
    (target_rate.to_double() / source_rate.to_double()).min(1.0)
  let bank = if source_rate == target_rate {
    []
  } else {
    @dsp.sinc_bank(256, cutoff)
  }
  {
    source_rate,
    target_rate,
    channels,
    bank,
    history: Array::make(32 * channels, 0),
    phase: 0,
    index: 0,
    primed: false,
  }
}

///|
fn Resampler::delay_us(self : Resampler) -> Int64 {
  if self.source_rate == self.target_rate {
    return 0L
  }
  ((16000000 + self.source_rate / 2) / self.source_rate).to_int64()
}

///|
/// Step with an integer remainder, carrying phase and history across chunks.
fn Resampler::process(self : Resampler, samples : Array[Int32]) -> Array[Int32] {
  if self.source_rate == self.target_rate || samples.is_empty() {
    return samples
  }
  let ch = self.channels
  let frames = samples.length() / ch
  if !self.primed {
    for i in 0..<self.history.length() {
      self.history[i] = samples[i % ch]
    }
    self.primed = true
  }
  let output = []
  while self.index < frames {
    let scaled = self.phase.to_double() * 256.0 / self.target_rate.to_double()
    let row = scaled.to_int()
    let alpha = scaled - row.to_double()
    let a = self.bank[row]
    let b = self.bank[row + 1]
    for c in 0..<ch {
      let mut acc = 0.0
      for t in 0..<32 {
        let idx = (self.index + 1 + t) * ch + c
        let sample = if idx < 32 * ch {
          self.history[idx]
        } else {
          samples[idx - 32 * ch]
        }
        acc += sample.to_double() * (a[t] + alpha * (b[t] - a[t]))
      }
      output.push(round_sample(acc))
    }
    let next = self.phase + self.source_rate
    self.index += next / self.target_rate
    self.phase = next % self.target_rate
  }
  self.index -= frames
  for i in 0..<(32 * ch) {
    let src = frames * ch + i
    self.history[i] = if src < 32 * ch {
      self.history[src]
    } else {
      samples[src - 32 * ch]
    }
  }
  output
}
