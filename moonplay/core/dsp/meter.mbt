///|
/// Offline stereo BS.1770 meter. Keep four 100 ms energy bins and a single
/// number per overlapping 400 ms block, independent of the PCM clip size.
pub struct Meter {
  priv shelf : Section
  priv high_pass : Section
  priv hop : Int32
  priv bins : Array[Double]
  priv blocks : Array[Double]
  priv mut frames : Int64
  priv mut total : Double
  priv history : Array[Array[Double]]
  priv taps : Array[Array[Double]]
  priv mut peak : Double
}

///|
#derive(ToJson, FromJson)
pub struct Loudness {
  integrated_lufs : Double
  true_peak_db : Double
  gain_db : Double
}

///|
/// Adapted from the reference sender's audio/loudness.rs. The two sections
/// are recomputed at each native rate without re-quantizing weighted samples.
pub fn Meter::new(rate : Int32) -> Meter raise {
  guard rate >= 8000 && rate <= 384000 else {
    fail("unsupported metering rate")
  }
  let k = @math.tan(@math.PI * 1681.974450955533 / rate.to_double())
  let v = @math.pow(10.0, 3.999843853973347 / 20.0)
  let q = k / 0.7071752369554196
  let a = 1.0 + q + k * k
  let b = @math.pow(v, 0.4996667741545416) * q
  let shelf : Section = {
    b0: (v + b + k * k) / a,
    b1: 2.0 * (k * k - v) / a,
    b2: (v - b + k * k) / a,
    a1: 2.0 * (k * k - 1.0) / a,
    a2: (1.0 - q + k * k) / a,
    z1: [0.0, 0.0],
    z2: [0.0, 0.0],
  }
  let f = @math.tan(@math.PI * 38.13547087602444 / rate.to_double())
  let g = f / 0.5003270373238773
  let d = 1.0 + g + f * f
  let high_pass : Section = {
    b0: 1.0 / d,
    b1: -2.0 / d,
    b2: 1.0 / d,
    a1: 2.0 * (f * f - 1.0) / d,
    a2: (1.0 - g + f * f) / d,
    z1: [0.0, 0.0],
    z2: [0.0, 0.0],
  }
  {
    shelf,
    high_pass,
    hop: rate / 10,
    bins: Array::make(4, 0.0),
    blocks: [],
    frames: 0L,
    total: 0.0,
    history: Array::makei(2, _ => Array::make(64, 0.0)),
    taps: sinc_bank(4, 0.9),
    peak: 0.0,
  }
}

///|
fn Meter::measure_peak(
  self : Meter,
  ch : Int32,
  pos : Int32,
  x : Double,
) -> Unit {
  let buffer = self.history[ch]
  buffer[pos] = x
  buffer[pos + 32] = x
  self.peak = self.peak.max(x.abs())
  for phase in 0..<4 {
    let row = self.taps[phase]
    let mut sum = 0.0
    for k in 0..<32 {
      sum += row[k] * buffer[pos + 1 + k]
    }
    self.peak = self.peak.max(sum.abs())
  }
}

///|
/// Supply signed 24-bit stereo frames. Pass a shorter view for the final
/// block so that any loop padding cannot bias the measured level.
pub fn Meter::push(self : Meter, pcm : ArrayView[Int32]) -> Unit {
  let hop = self.hop.to_int64()
  for i in 0..<(pcm.length() / 2) {
    let mut energy = 0.0
    for ch in 0..<2 {
      let x = pcm[i * 2 + ch].to_double() / 8388608.0
      let y = self.high_pass.tick(ch, self.shelf.tick(ch, x))
      energy += y * y
      self.measure_peak(ch, (self.frames % 32L).to_int(), x)
    }
    self.total += energy
    let slot = (self.frames / hop % 4L).to_int()
    if self.frames % hop == 0L {
      self.bins[slot] = 0.0
    }
    self.bins[slot] += energy
    self.frames += 1L
    if self.frames % hop == 0L && self.frames >= 4L * hop {
      self.blocks.push(
        self.bins.fold(init=0.0, (s, v) => s + v) / (4.0 * self.hop.to_double()),
      )
    }
  }
}

///|
/// Flush the interpolation delay, apply the -70 LUFS and -10 LU gates, and
/// limit the gain for a -18 LUFS target to -1 dBTP at the measured peak.
pub fn Meter::finish(self : Meter) -> Loudness {
  for i in 0..<31 {
    for ch in 0..<2 {
      self.measure_peak(ch, ((self.frames + i.to_int64()) % 32L).to_int(), 0.0)
    }
  }
  let threshold = @math.pow(10.0, (-70.0 + 0.691) / 10.0)
  fn mean_above(limit : Double) -> Double {
    let mut sum = 0.0
    let mut count = 0
    for z in self.blocks {
      if z > limit {
        sum += z
        count += 1
      }
    }
    sum / count.max(1).to_double()
  }
  let mean = if self.blocks.is_empty() {
    self.total / self.frames.max(1L).to_double()
  } else {
    mean_above(threshold.max(mean_above(threshold) * 0.1))
  }
  let integrated_lufs = -0.691 + 10.0 * @math.log10(mean.max(threshold))
  let true_peak_db = 20.0 * @math.log10(self.peak.max(1.0e-9))
  let gain_db = if mean <= threshold {
    0.0
  } else {
    (-18.0 - integrated_lufs).min(-1.0 - true_peak_db)
  }
  { integrated_lufs, true_peak_db, gain_db, }
}
