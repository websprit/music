///|
/// For rates like 11025 Hz a tick is a fractional number of input frames.
/// Read through ceil(end), carrying both the sub-frame input position and
/// the few extra stereo samples produced by upsampling into the next tick.
priv struct Packetizer {
  lane : Resampler
  mut remainder : Int32
  mut pending : Array[Int32]
}

///|
fn Packetizer::new(rate : Int32, phase~ : Int32 = 0) -> Packetizer {
  let lane = Resampler::new(rate, 48000, 2)
  lane.phase = phase
  { lane, remainder: phase, pending: [], }
}

///|
fn Packetizer::count(self : Packetizer) -> Int32 {
  let end = self.remainder + 960 * self.lane.source_rate
  let n = (end + 47999) / 48000
  self.remainder = end - n * 48000
  n
}

///|
fn Packetizer::convert(self : Packetizer, data : Array[Int32]) -> Array[Int32] {
  let out = self.lane.process(data)
  if self.pending.is_empty() && out.length() == 1920 {
    return out
  }
  self.pending.append(out)
  let result = self.pending[:1920].to_owned()
  self.pending = self.pending[1920:].to_owned()
  result
}
