// Copyright 2026 Contributors to the original C++ client (revision 6f5da13)
// SPDX-License-Identifier: Apache-2.0
// Adapted from src/audio_drift_controller.cpp and src/sync_task.cpp.

///|
/// The host supplies the count of unplayed PCM frames and a way to discard
/// pending audio on a seek. None means no reliable observation at this time.
pub(all) struct Playout {
  lead_us : Int64
  queued_frames : () -> Int32?
  flush : () -> Unit raise
}

///|
priv struct Drift {
  mut last : Int64?
  mut ppm : Double
  mut integral : Double
}

///|
fn Drift::new() -> Drift {
  { last: None, ppm: 0.0, integral: 0.0, }
}

///|
/// Positive endpoint error means the DAC would finish early. A negative
/// correction produces more samples, slowing down source consumption.
fn Drift::update(self : Drift, error_us : Int64, now : Int64) -> Double {
  guard self.last is Some(previous) else {
    self.last = Some(now)
    return self.ppm
  }
  let elapsed = now - previous
  if elapsed < 250000L {
    return self.ppm
  }
  self.last = Some(now)
  let error = if error_us.abs() <= 100L {
    0.0
  } else {
    -error_us.to_double() / 1000000.0
  }
  let next = self.integral + error * elapsed.to_double() / 1000000.0
  let wanted = 2000.0 * error + 1000.0 * next
  if wanted.abs() <= 500.0 || wanted * error < 0.0 {
    self.integral = next
  }
  let target = wanted.clamp(min=-500.0, max=500.0)
  self.ppm += (target - self.ppm).clamp(min=-10.0, max=10.0)
  self.ppm
}

///|
priv struct Adaptive {
  format : @core.AudioFormat
  mut drift : Drift
  mut converter : Asrc
  mut primed : Bool
  mut discontinuities : Int32
}

///|
fn Adaptive::new(format : @core.AudioFormat) -> Adaptive {
  {
    format,
    drift: Drift::new(),
    converter: Asrc::new(),
    primed: false,
    discontinuities: 0,
  }
}

///|
/// Insert startup silence only once. In steady state use the actual delay
/// reported by the sink, including the samples retained by the sinc filter.
fn Adaptive::render(
  self : Adaptive,
  pcm : BytesView,
  ahead : Int64,
  queued : Int32?,
  now : Int64,
) -> Bytes {
  let rate = self.format.sample_rate
  let width = self.format.bit_depth / 8
  let retained = self.converter.retained()
  let delay = @core.timeline_offset_us(
    queued.unwrap_or(0).max(0).to_int64() + retained,
    rate,
  )
  let error = (ahead - delay).clamp(min=-100000L, max=100000L)
  if !self.primed || (queued is Some(_) && error.abs() > 5000L) {
    if self.primed {
      self.discontinuities += 1
      self.drift = Drift::new()
      self.converter = Asrc::new()
    }
    self.primed = true
    let frames = ((ahead -
    @core.timeline_offset_us(queued.unwrap_or(0).max(0).to_int64(), rate)).clamp(
      min=-100000L,
      max=100000L,
    ) *
    rate.to_int64() /
    1000000L).to_int()
    if frames < 0 {
      let cut = (-frames * 2 * width).min(pcm.length())
      if cut == pcm.length() {
        self.primed = false
        return b""
      }
      return self.converter.process(pcm[cut:], width, 0.0)
    }
    let silence = Bytes::make(frames * width * 2, 0)
    return silence + self.converter.process(pcm, width, 0.0)
  }
  if queued is Some(_) {
    ignore(self.drift.update(error, now))
  }
  self.converter.process(pcm, width, self.drift.ppm)
}
