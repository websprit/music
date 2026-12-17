// Copyright 2026 Contributors to the original C++ client (revision 6f5da13)
// SPDX-License-Identifier: Apache-2.0
// Adapted from the C++ client's src/output_audio_processor.cpp.

///|
/// Left and right outputs are convex combinations of the two source channels.
/// Each coefficient gives the contribution from the left input.
priv struct Ramp {
  mut current : Double
  mut target : Double
  mut remaining : Int32
}

///|
fn Ramp::new(v : Double) -> Ramp {
  { current: v, target: v, remaining: 0, }
}

///|
fn Ramp::set(self : Ramp, target : Double, frames : Int32) -> Unit {
  if frames == 0 {
    self.current = target
  }
  self.target = target
  self.remaining = frames
}

///|
fn Ramp::next(self : Ramp) -> Double {
  if self.remaining > 0 {
    self.current += (self.target - self.current) / self.remaining.to_double()
    self.remaining -= 1
    if self.remaining == 0 {
      self.current = self.target
    }
  }
  self.current
}

///|
pub struct Output {
  mut volume : Int32
  mut acoustic_delay_us : Int32
  mut audio_latency_us : Int32
  mut muted : Bool
  mut role : String
  mut dirty : Bool
  priv gain : Ramp
  priv focus : Ramp
  mut lost : Bool
  priv left : Ramp
  priv right : Ramp
}

///|
pub fn Output::new() -> Output {
  {
    volume: 100,
    acoustic_delay_us: 0,
    audio_latency_us: 0,
    muted: false,
    role: "stereo",
    dirty: false,
    gain: Ramp::new(1.0),
    focus: Ramp::new(1.0),
    lost: false,
    left: Ramp::new(1.0),
    right: Ramp::new(0.0),
  }
}

///|
pub fn Output::set_role(self : Output, role : String, ramp : Int32) -> Unit {
  let (l, r) = match role {
    "left" => (1.0, 1.0)
    "right" => (0.0, 0.0)
    "mono" => (0.5, 0.5)
    _ => (1.0, 0.0)
  }
  self.left.set(l, ramp)
  self.right.set(r, ramp)
  self.role = role
}

///|
pub fn Output::command(
  self : Output,
  cmd : @core.PlayerCommand,
  rate : Int32,
) -> Unit {
  let ramp = rate / 100
  self.dirty = true
  match cmd {
    AcousticDelay(us) => {
      self.acoustic_delay_us = us
      return
    }
    Volume(volume) => self.volume = volume
    Mute(muted) => self.muted = muted
    ChannelRole(role) => {
      self.set_role(role, ramp)
      return
    }
  }
  let normalized = self.volume.to_double() / 100.0
  let gain = if self.muted { 0.0 } else { normalized * normalized.sqrt() }
  self.gain.set(gain, ramp)
}

///|
pub fn read_sample(data : BytesView, start : Int32, width : Int32) -> Int32 {
  let base = data[start].to_int() | (data[start + 1].to_int() << 8)
  if width == 2 {
    base << 16 >> 16
  } else {
    (base | (data[start + 2].to_int() << 16)) << 8 >> 8
  }
}

///|
pub fn write_sample(
  out : @buffer.Buffer,
  value : Double,
  width : Int32,
) -> Unit {
  let n = value.round().to_int()
  out.write_byte(n.to_byte())
  out.write_byte((n >> 8).to_byte())
  if width == 3 {
    out.write_byte((n >> 16).to_byte())
  }
}

///|
/// Render just before the sink, so controls affect already buffered audio.
/// Unity stereo is bit-exact and does not allocate a new audio buffer.
pub fn Output::render(
  self : Output,
  frame : @core.Frame,
  bits : Int32,
) -> @core.Frame {
  if self.gain.remaining == 0 &&
    self.focus.remaining == 0 &&
    self.focus.current == 1.0 &&
    self.left.remaining == 0 &&
    self.right.remaining == 0 &&
    self.role == "stereo" &&
    self.gain.current == 1.0 {
    return frame
  }
  let data = frame.payload
  let width = bits / 8
  let out = @buffer.Buffer(capacity=data.length())
  for base = 0; base < data.length(); base = base + 2 * width {
    let l = read_sample(data, base, width).to_double()
    let r = read_sample(data, base + width, width).to_double()
    let g = self.gain.next() * self.focus.next()
    write_sample(out, (r + (l - r) * self.left.next()) * g, width)
    write_sample(out, (r + (l - r) * self.right.next()) * g, width)
  }
  { ..frame, payload: out.to_bytes()[:], }
}

///|
/// Fixed output latency excludes the ring buffer accounted for by the DAC
/// queue. Both offsets advance playback without changing the wire PTS.
pub fn Output::advance_us(self : Output) -> Int64 {
  self.audio_latency_us.to_int64() + self.acoustic_delay_us.to_int64()
}

///|
pub fn Output::state(self : Output, playing : Bool) -> @core.Message {
  let status = if self.lost {
    "external_source"
  } else if playing {
    "synchronized"
  } else {
    "synchronizing"
  }
  {
    kind: "client/state",
    payload: {
      "available": Json(!self.lost),
      "player": {
        "state": Json(status),
        "volume": Json(self.volume),
        "channel_role": Json(self.role),
        "muted": Json(self.muted),
        "acoustic_delay_us": Json(self.acoustic_delay_us),
        "audio_latency_us": Json(self.audio_latency_us),
      },
    },
  }
}

///|
pub fn Output::set_focus(
  self : Output,
  lost : Bool,
  scale : Double,
  frames : Int32,
) -> Unit {
  self.lost = lost
  self.focus.set(scale, frames)
  self.dirty = true
}

///|
pub fn Output::set_latency(self : Output, us : Int32) -> Unit {
  self.audio_latency_us = us
}

///|
pub fn Output::mark_sent(self : Output) -> Unit {
  self.dirty = false
}
