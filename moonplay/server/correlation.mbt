///|
/// A 150 ms logarithmic sweep from 600 Hz to 6 kHz with a Hann envelope.
fn probe_samples(rate : Int32) -> Array[Double] {
  let size = rate * 150 / 1000
  let k = 2.0 *
    @math.PI *
    600.0 *
    (size.to_double() / rate.to_double()) /
    @math.ln(10.0)
  Array::makei(size, i => {
    let window = 0.5 *
      (1.0 - @math.cos(2.0 * @math.PI * i.to_double() / (size - 1).to_double()))
    window *
    @math.sin(k * (@math.pow(10.0, i.to_double() / size.to_double()) - 1.0))
  })
}

///|
/// Iterative radix-2 transform on one bounded search interval. The inverse
/// scale cancels both in the peak ratio and in the parabolic interpolation.
/// The largest window contains 262144 bins. Bound work between yields so
/// sockets, time probes and other rooms keep their 20 ms deadlines.
async fn fft(re : Array[Double], im : Array[Double], inverse : Bool) -> Unit {
  let n = re.length()
  let mut j = 0
  for i in 1..<n {
    if (i & 16383) == 0 {
      @async.pause()
    }
    let mut bit = n >> 1
    while (j & bit) != 0 {
      j = j ^ bit
      bit = bit >> 1
    }
    j = j ^ bit
    if i < j {
      let a = re[i]
      let b = im[i]
      re[i] = re[j]
      im[i] = im[j]
      re[j] = a
      im[j] = b
    }
  }
  let mut width = 2
  while width <= n {
    @async.pause()
    let angle = (if inverse { 2.0 } else { -2.0 }) *
      @math.PI /
      width.to_double()
    let cr = @math.cos(angle)
    let ci = @math.sin(angle)
    let half = width / 2
    for start = 0; start < n; start = start + width {
      let mut wr = 1.0
      let mut wi = 0.0
      for i in start..<(start + half) {
        if (i & 8191) == 0 && i != 0 {
          @async.pause()
        }
        let b = i + half
        let tr = re[b] * wr - im[b] * wi
        let ti = re[b] * wi + im[b] * wr
        re[b] = re[i] - tr
        im[b] = im[i] - ti
        re[i] += tr
        im[i] += ti
        let next = wr * cr - wi * ci
        wi = wr * ci + wi * cr
        wr = next
      }
    }
    width *= 2
  }
}

///|
priv struct Arrival {
  sample : Double
  snr : Double
}

///|
/// Correlate against the known chirp. Clamp the PHAT denominator near the
/// band edges to avoid magnifying bins with little useful probe energy.
async fn arrival(
  signal : Array[Double],
  probe : Array[Double],
  rate : Int32,
  center : Int32,
  radius : Int32,
) -> Arrival {
  let first = (center - radius).max(0)
  let last = (center + radius).min(signal.length() - probe.length())
  guard last - first > rate / 40 else { fail("recording too short") }
  let mut n = 1
  let count = last - first + probe.length()
  while n < count + probe.length() {
    n *= 2
  }
  let x = Array::make(n, 0.0)
  let y = Array::make(n, 0.0)
  let a = Array::make(n, 0.0)
  let b = Array::make(n, 0.0)
  for i in 0..<count {
    if (i & 32767) == 0 {
      @async.pause()
    }
    x[i] = signal[first + i]
  }
  for i, v in probe {
    a[i] = v
  }
  fft(x, y, false)
  fft(a, b, false)
  let mut peak = 0.0
  for i in 0..<n {
    if (i & 16383) == 0 {
      @async.pause()
    }
    let hz = i.min(n - i).to_double() * rate.to_double() / n.to_double()
    let re = x[i] * a[i] + y[i] * b[i]
    let im = y[i] * a[i] - x[i] * b[i]
    let mag = if hz >= 600.0 && hz <= 6000.0 {
      (re * re + im * im).sqrt()
    } else {
      0.0
    }
    x[i] = re
    y[i] = im
    a[i] = mag
    peak = peak.max(mag)
  }
  guard peak > 0.00001 else { fail("no acoustic probe detected") }
  for i in 0..<n {
    if (i & 16383) == 0 {
      @async.pause()
    }
    let w = if a[i] == 0.0 { 0.0 } else { 1.0 / a[i].max(peak * 0.002) }
    x[i] *= w
    y[i] *= w
  }
  fft(x, y, true)
  let mut best = 0
  for i in 0..<=(last - first) {
    if (i & 32767) == 0 {
      @async.pause()
    }
    x[i] = x[i].abs()
    if x[i] > x[best] {
      best = i
    }
  }
  let mut noise = 0.0
  let mut samples = 0
  for i in 0..<=(last - first) {
    if (i & 32767) == 0 {
      @async.pause()
    }
    if (i - best).abs() > rate / 200 {
      noise += x[i] * x[i]
      samples += 1
    }
  }
  let rms = (noise / samples.max(1).to_double()).sqrt().max(1.0e-12)
  // A direct path may be weaker than a reflection. Search back 25 ms for
  // a separate local maximum above both the noise and sidelobe floors.
  let threshold = (x[best] * 0.52).max(9.0 * rms)
  for i in (best - rate / 40).max(1)..<(best - rate / 1500) {
    if x[i] > threshold && x[i] >= x[i - 1] && x[i] >= x[i + 1] {
      best = i
      break
    }
  }
  let mut shift = 0.0
  if best > 0 && best < last - first {
    let denom = x[best - 1] + x[best + 1] - 2.0 * x[best]
    if denom.abs() > 1.0e-10 {
      shift = (0.5 * (x[best - 1] - x[best + 1]) / denom).clamp(
        min=-0.5,
        max=0.5,
      )
    }
  }
  {
    sample: (first + best).to_double() + shift,
    snr: 20.0 * @math.log10((x[best] / rms).max(1.0e-12)),
  }
}

///|
async fn recording_samples(bytes : Bytes) -> (Int32, Array[Double]) {
  guard bytes.length() <= 16777216 else { fail("recording exceeds 16 MiB") }
  let dir = @fs.tmpdir(prefix="moonplay-mic")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/measurement.wav"
  @fs.write_file(path, bytes, permission=0o600)
  let file = @fs.open(path, mode=ReadOnly)
  defer file.close()
  let wav = Wav::read_header(file)
  let rate = wav.rate
  guard rate >= 16000 && rate <= 96000 && wav.frames <= rate.to_int64() * 30L else {
    fail("unsupported recording")
  }
  let signal = Array::make(wav.frames.to_int(), 0.0)
  let mut offset = 0
  while offset < signal.length() {
    let chunk = wav.chunk(offset.to_int64())
    for i in 0..<(rate / 50).min(signal.length() - offset) {
      signal[offset + i] = (chunk[2 * i] + chunk[2 * i + 1]).to_double() /
        16777216.0
    }
    offset += rate / 50
  }
  (rate, signal)
}
