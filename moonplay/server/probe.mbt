///|
/// A private encoder per participant prevents one speaker's probe from
/// appearing in another speaker's stateful Opus stream.
priv struct ProbeSink {
  device : Player
  wave : Array[Double]
  encoder : @opus.Encoder?
}

///|
fn ProbeSink::send(
  self : ProbeSink,
  now : Int64,
  pts : Int64,
  tick : Int32,
  slot : Int32,
  identify : Bool,
) -> Unit raise {
  let p = self.device
  if p.closed || !p.available {
    return
  }
  let f = p.format
  let length = f.sample_rate / 50
  let chunk = Array::makei(length * f.channels, i => {
    let frame = length * tick + i / f.channels
    if identify {
      let local_frame = frame - f.sample_rate / 5
      if local_frame < 0 || local_frame >= f.sample_rate * 9 / 10 {
        return 0
      }
      let pos = (local_frame % (f.sample_rate * 3 / 10)).to_double() /
        f.sample_rate.to_double()
      if pos >= 0.15 {
        return 0
      }
      let envelope = @math.sin(@math.PI * pos / 0.15)
      return round_sample(
        1200000.0 *
        envelope *
        envelope *
        @math.sin(2.0 * @math.PI * 880.0 * pos),
      )
    }
    let pos = frame -
      (f.sample_rate.to_int64() * (600 + slot * 1200).to_int64() / 1000L).to_int()
    if pos >= 0 && pos < self.wave.length() {
      round_sample(4194303.0 * self.wave[pos])
    } else {
      0
    }
  })
  let raw = encode_pcm(chunk, f.bit_depth)
  let payload = if self.encoder is Some(enc) {
    enc.encode(raw)
  } else if f.codec == "flac" {
    @flac.Stream::new({ ..f, codec: "pcm", }).encode(raw, tick)
  } else {
    raw
  }
  let frame : @core.Frame = {
    kind: @core.AUDIO_CHUNK,
    timestamp_us: pts - (if self.encoder is Some(e) { e.delay_us } else { 0L }),
    payload: payload[:],
  }
  p.enqueue(now, frame.timestamp_us, frame.encode())
}

///|
fn Room::begin_probe(
  self : Room,
  ids : Array[String],
  group : @async.TaskGroup[Unit],
) -> Unit {
  self.measuring = true
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    let now = @transport.now_us() - self.origin
    let t = self.timeline
    let was = t.state
    t.restart(t.position(now))
    let outputs : Map[String, ProbeSink] = Map([])
    defer {
      self.measuring = false
      self.lanes.clear()
      self.reset_codec()
      for _, p in self.players {
        if p.audio() && !p.closed {
          p.flush()
          p.send_control(self.group_message())
          p.send_control({
            kind: "stream/clear",
            payload: { "roles": ["player"] },
          })
          if was == Playing {
            p.start_stream()
          } else {
            p.send_control({
              kind: "stream/end",
              payload: { "roles": ["player"] },
            })
          }
        }
      }
    }
    for id, p in self.players {
      if !p.audio() || p.closed {
        continue
      }
      p.flush()
      p.send_control({ kind: "stream/clear", payload: { "roles": ["player"] }, })
      if !ids.contains(id) {
        continue
      }
      p.start_stream()
      let encoder = if p.format.codec == "opus" {
        @opus.Encoder::new()
      } else {
        None
      }
      guard p.format.codec != "opus" || encoder is Some(_) else {
        fail("missing probe encoder")
      }
      outputs[id] = {
        device: p,
        wave: probe_samples(p.format.sample_rate),
        encoder,
      }
    }
    let single = ids.length() == 1
    let ticks = if single { 65 } else { 78 + 60 * ids.length() }
    let base = now + self.prepare_ahead()
    for tick in 0..<ticks {
      let at = now + tick.to_int64() * 20000L
      let remaining = at - (@transport.now_us() - self.origin)
      if remaining > 0L {
        @async.sleep(((remaining + 999L) / 1000L).to_int())
      }
      for i, id in ids {
        guard outputs.get(id) is Some(out) &&
          self.players.get(id) is Some(p) &&
          !p.closed &&
          p.available &&
          physical_equal(out.device, p) else {
          return
        }
        let slot = if i == 0 && tick >= 30 + 60 * ids.length() {
          ids.length()
        } else {
          i
        }
        out.send(
          at,
          base + LEAD_US + tick.to_int64() * 20000L,
          tick,
          slot,
          single,
        )
      }
    }
    let end = base + ticks.to_int64() * 20000L + LEAD_US
    while @transport.now_us() - self.origin < end {
      let cursor = @transport.now_us() - self.origin
      for _, out in outputs {
        if !out.device.closed {
          out.device.drain(cursor)
        }
      }
      @async.sleep(10)
    }
  })
}
