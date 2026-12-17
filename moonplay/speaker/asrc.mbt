// Copyright 2026 Contributors to the original C++ client (revision 6f5da13)
// SPDX-License-Identifier: Apache-2.0
// Stereo S16/S24 adaptation of src/windowed_sinc_resampler.cpp.

///|
const UNIT : Int64 = 4294967296L

///|
const Q30 : Int64 = 1073741824L

///|
priv struct Asrc {
  mut samples : Array[Int32]
  mut phase : Int64
}

///|
fn Asrc::new() -> Asrc {
  { samples: Array::make(30, 0), phase: 0L, }
}

///|
let coefficients : Array[Array[Int64]] = @dsp.sinc_bank(128, 0.94).map(row => {
  let q = row.map(x => {
    let v = x * Q30.to_double()
    (if v < 0.0 { -(-v).round() } else { v.round() }).to_int64()
  })
  q[15] += Q30 - q.fold(init=0L, (a, b) => a + b)
  q
})

///|
fn Asrc::retained(self : Asrc) -> Int64 {
  (self.samples.length() / 2 - 15).to_int64() - ((self.phase + UNIT / 2L) >> 32)
}

///|
fn emit(out : @buffer.Buffer, acc : Int64, width : Int32) -> Unit {
  let rounded = (acc + (if acc < 0L { -Q30 / 2L } else { Q30 / 2L })) / Q30
  let bound = 1 << (width * 8 - 1)
  let sample = rounded.to_int().clamp(min=-bound, max=bound - 1)
  out.write_byte(sample.to_byte())
  out.write_byte((sample >> 8).to_byte())
  if width == 3 {
    out.write_byte((sample >> 16).to_byte())
  }
}

///|
/// Keep a 15-frame history and 16-frame lookahead across all packet boundaries.
/// Q32 phase avoids cumulative rounding when ppm changes between chunks.
fn Asrc::process(
  self : Asrc,
  pcm : BytesView,
  width : Int32,
  ppm : Double,
) -> Bytes {
  let samples = self.samples
  for i in 0..<(pcm.length() / width) {
    samples.push(@render.read_sample(pcm, i * width, width))
  }
  let frames = samples.length() / 2
  let step = ((1.0 + ppm.clamp(min=-500.0, max=500.0) / 1000000.0) *
    UNIT.to_double())
    .round()
    .to_int64()
  let out = @buffer.Buffer(capacity=pcm.length() + 64)
  while (self.phase >> 32).to_int() + 32 <= frames {
    let base = (self.phase >> 32).to_int() * 2
    let sub = self.phase & (UNIT - 1L)
    if step == UNIT && sub == 0L {
      emit(out, samples[base + 30].to_int64() * Q30, width)
      emit(out, samples[base + 31].to_int64() * Q30, width)
    } else {
      let scaled = sub * 128L
      let idx = (scaled >> 32).to_int()
      let mix = scaled & (UNIT - 1L)
      let a = coefficients[idx]
      let b = coefficients[idx + 1]
      let mut left = 0L
      let mut right = 0L
      let mut sum = 0L
      for tap in 0..<32 {
        let coeff = a[tap] + (((b[tap] - a[tap]) * mix) >> 32)
        sum += coeff
        left += samples[base + tap * 2].to_int64() * coeff
        right += samples[base + tap * 2 + 1].to_int64() * coeff
      }
      emit(out, left + samples[base + 30].to_int64() * (Q30 - sum), width)
      emit(out, right + samples[base + 31].to_int64() * (Q30 - sum), width)
    }
    self.phase += step
  }
  let consumed = (self.phase >> 32).to_int()
  self.samples = samples[2 * consumed:].to_owned()
  self.phase = self.phase & (UNIT - 1L)
  out.to_bytes()
}

///|
fn Asrc::drain(self : Asrc, width : Int32, ppm : Double) -> Bytes {
  let tail = self.process(Bytes::make(16 * 2 * width, 0), width, ppm)
  self.phase = 0L
  self.samples = Array::make(30, 0)
  tail
}
