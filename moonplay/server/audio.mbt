///|
/// Track only successfully queued data, in presentation order.
priv struct BufferTracker {
  capacity : Int32
  entries : @queue.Queue[(Int64, Int32, Int64)]
  mut bytes : Int32
  mut duration_us : Int64
}

///|
fn BufferTracker::new(capacity : Int32) -> BufferTracker {
  {
    capacity: if capacity <= 0 {
      1048576
    } else {
      capacity
    },
    entries: @queue.Queue([]),
    bytes: 0,
    duration_us: 0L,
  }
}

///|
fn BufferTracker::fits(
  self : BufferTracker,
  now : Int64,
  size : Int32,
  duration_us : Int64,
) -> Bool {
  while self.entries.peek() is Some((end_time, count, duration)) &&
        end_time <= now {
    ignore(self.entries.pop())
    self.bytes -= count
    self.duration_us -= duration
  }
  size <= self.capacity - self.bytes &&
  duration_us <= 30000000L - self.duration_us
}

///|
fn BufferTracker::register(
  self : BufferTracker,
  end_us : Int64,
  size : Int32,
  duration_us : Int64,
) -> Unit {
  self.entries.push((end_us, size, duration_us))
  self.bytes += size
  self.duration_us += duration_us
}

///|
/// One 100 ms period holds exactly 44 cycles of the Rust server's 440 Hz tone.
/// Five 20 ms chunks can be reused across all clients and all scheduler ticks.
fn tone_chunks() -> Array[Array[Int32]] {
  let mut phase = 0.0
  let turn = 2.0 * @math.PI
  Array::makei(5, _ => {
    let mono = Array::makei(960, _ => {
      let sample = (@math.sin(phase) * (8388607.0 * 0.25)).to_int()
      phase += turn * 440.0 / 48000.0
      if phase >= turn {
        phase -= turn
      }
      sample
    })
    stereo(mono, 1)
  })
}

///|
priv enum Outgoing {
  Text(String)
  Binary(Bytes)
  Time(Int64, Int64)
  Audio(Bytes, Int64, Int32)
}

///|
priv struct Player {
  session : SessionMarker
  mut reported : Reported
  mut pending_role : (String, Int64)?
  mut disruptions : Int32
  mut pressure : Bool
  mut total_drops : Int32
  name : String
  advertised_capacity : Int32
  peer : @socket.Addr?
  format : @core.AudioFormat
  hash : UInt32
  mut last_udp : Int64?
  mut closed : Bool
  mut audio_marked : Bool?
  tracker : BufferTracker
  out : @aqueue.Queue[Outgoing]
  waiting : @queue.Queue[(Int64, Bytes)]
  mut available : Bool
  mut ready_at : Int64
  mut generation : Int32
  mut role : String
  mut supported : Array[String]?
  mut roles : Array[String]
  mut artwork_channels : Array[Json]
  mut slow_writes : Int32
  mut worst_write : Int64
  mut buffer_extra : Int64
  mut pending_delay : (Int32, Int64)?
  mut acoustic_delay_us : Int32
  mut audio_latency_us : Int32
  mut pending_volume : (Int32, Int64)?
  mut pending_mute : (Bool, Int64)?
  mut volume : Int32
  mut muted : Bool
  mut state : String
  mut drops : Int32
}

///|
fn Player::stop(self : Player) -> Unit {
  self.closed = true
  self.waiting.clear()
  self.out.close(clear=true)
}

///|
priv struct Room {
  id : String
  mut name : String
  configured : Map[String, Bool]
  mut group_volume : Int32?
  mut group_mute : Bool?
  mut preserve_offsets : Bool
  mut pair : Stereo?
  mut removed : Bool
  origin : Int64
  mut rate : Int32
  players : Map[String, Player]
  mut app_input : Bool
  mut timeline : Timeline
  mut track : Track
  mut worker : @async.Task[Unit]?
  mut dsp_spec : Json
  mut processor : @dsp.Processor?
  mut prior_processor : @dsp.Processor?
  mut fade_dsp : Bool
  mut measuring : Bool
  mut calibration : Calibration?
  mut playlist : Playlist?
  mut preview : Preview?
  lanes : Map[Int32, Resampler]
  mut encoder : @opus.Encoder?
  mut opus_active : Bool
  mut bitrate : Int32
  mut stable_seconds : Int32
  mut frame_index : Int32
}

///|
/// Hold back packets for small receivers without moving the shared playhead.
/// Keep packets outside the receiver's 600 ms window here. A device can
/// report up to 5 s each of acoustic delay and fixed output latency.
/// All recipients of the same format share the underlying encoded Bytes.
fn Player::enqueue(
  self : Player,
  now : Int64,
  pts : Int64,
  wire : Bytes,
) -> Unit raise {
  if self.waiting.length() >= 532 {
    ignore(self.waiting.pop())
    self.drop_packet()
  }
  self.waiting.push((pts, wire))
  self.drain(now)
}

///|
fn Player::drain(self : Player, now : Int64) -> Unit raise {
  let playhead = now + self.advance_us()
  while self.waiting.peek() is Some((time, packet)) {
    if time > playhead + LEAD_US + self.buffer_extra {
      break
    }
    if time + 20000L <= playhead {
      ignore(self.waiting.pop())
      self.drop_packet()
      continue
    }
    if !self.tracker.fits(playhead, packet.length(), 20000L) {
      break
    }
    ignore(self.waiting.pop())
    if self.out.try_put(Audio(packet, time, self.generation)) {
      self.tracker.register(time + 20000L, packet.length(), 20000L)
      self.drops = 0
    } else {
      self.drop_packet()
    }
  }
  if self.drops >= 150 {
    self.stop()
  }
}

///|
fn Player::advance_us(self : Player) -> Int64 {
  self.acoustic_delay_us.to_int64() + self.audio_latency_us.to_int64()
}

///|
/// Grow the encoding horizon without retiming another speaker's PTS. Keep
/// the high-water mark until a transport reset so that a drop in delay does
/// not suspend dispatch to receivers with smaller queues.
fn Room::prepare_ahead(self : Room) -> Int64 {
  let t = self.timeline
  for _, p in self.players {
    if p.audio() && p.available && !p.closed {
      t.ahead = t.ahead.max(p.advance_us() + p.buffer_extra)
    }
  }
  t.ahead
}

///|
fn Room::reset_codec(self : Room) -> Unit {
  if self.opus_active {
    self.encoder = @opus.Encoder::new(bitrate=self.bitrate)
    self.opus_active = false
  }
}

///|
/// Resample once per output rate and encode once per (codec, rate, depth).
/// All clients consume the same timeline, including filter delay compensation.
fn Room::publish(
  self : Room,
  now : Int64,
  pts : Int64,
  samples : Array[Int32],
) -> Unit raise {
  let converted : Map[Int32, Array[Int32]] = Map([])
  let encoded : Map[(String, Int32, Int32, Int32), Bytes] = Map([])
  let mut has_opus = false
  self.visualize(pts, samples)
  for _, player in self.players {
    if !player.audio() ||
      player.closed ||
      !player.available ||
      now < player.ready_at {
      continue
    }
    let format = player.format
    let rate = format.sample_rate
    let key = (format.codec, rate, format.bit_depth, format.channels)
    let resampler = self.lanes.get_or_init(rate, () => {
      Resampler::new(self.rate, rate, 2)
    })
    let encoder = if format.codec == "opus" {
      guard self.encoder is Some(enc) else {
        player.stop()
        continue
      }
      has_opus = true
      Some(enc)
    } else {
      None
    }
    let presentation = pts -
      resampler.delay_us() -
      (if encoder is Some(enc) { enc.delay_us } else { 0L })
    let wire = encoded.get_or_init(key, () => {
      let pcm = converted.get_or_init(rate, () => resampler.process(samples))
      let raw = if format.channels == 1 {
        encode_pcm(
          Array::makei(pcm.length() / 2, i => (pcm[2 * i] + pcm[2 * i + 1]) / 2),
          format.bit_depth,
        )
      } else {
        encode_pcm(pcm, format.bit_depth)
      }
      let payload = if encoder is Some(enc) {
        enc.encode(raw)
      } else if format.codec == "flac" {
        @flac.Stream::new({ ..format, codec: "pcm", }).encode(
          raw,
          self.frame_index,
        )
      } else {
        raw
      }
      let message : @core.Frame = {
        kind: @core.AUDIO_CHUNK,
        timestamp_us: presentation,
        payload: payload[:],
      }
      message.encode()
    })
    player.enqueue(now, presentation, wire)
  }
  self.frame_index = (self.frame_index + 1) & 0x7fffffff
  if !has_opus {
    self.reset_codec()
  }
  self.opus_active = has_opus
  self.lanes.retain((rate, _) => converted.contains(rate))
}

///|
async fn Room::stream(
  self : Room,
  multi : Multiroom,
  group : @async.TaskGroup[Unit],
) -> Unit {
  let source = self.track.source
  let tone = tone_chunks()
  let reader = source.map(src => (src.reader)())
  let mut tick = 0L
  let timeline = self.timeline
  while !self.removed {
    if self.measuring {
      @async.sleep(10)
      continue
    }
    let now = @transport.now_us() - self.origin
    if self.track.live is Some(input) {
      input.expire(now + self.origin)
    }
    // Drain the last packet even if its receiver disconnected. A late tick
    // must not keep extending the end of a finite queue.
    let end_of_list = timeline.epoch is Some(_) &&
      timeline.frames > 0L &&
      timeline.first_frame + tick * (self.rate / 50).to_int64() >=
      timeline.frames &&
      self.playlist is Some(list) &&
      list.successor(true) is None
    if timeline.state == Playing &&
      (
        end_of_list ||
        (self.track.live is Some(live) && live.finished && live.buffered == 0)
      ) {
      let until = if timeline.epoch is Some(epoch) {
        epoch + tick * 20000L + LEAD_US
      } else {
        now
      }
      if until > now {
        for _, p in self.players {
          if !p.closed {
            p.drain(now)
          }
        }
        @async.sleep(5)
      } else {
        multi.finish_track(self, group)
      }
      continue
    }
    if !self.players
      .values()
      .any(p => !p.closed && (p.audio() || p.roles.contains("visualizer@v1"))) ||
      timeline.state != Playing {
      self.reset_codec()
      tick = 0L
      if timeline.epoch is Some(_) {
        timeline.restart(timeline.position(now))
      }
      self.lanes.clear()
      @async.sleep(10)
      continue
    }
    if timeline.epoch is None &&
      !self.players
      .values()
      .any(p => {
        ((p.audio() && p.available) || p.roles.contains("visualizer@v1")) &&
        !p.closed &&
        now >= p.ready_at
      }) {
      @async.sleep(5)
      continue
    }
    let generation = timeline.generation
    if self.track.live is Some(live) {
      if live.buffered == 0 && timeline.epoch is None {
        @async.sleep(5)
        continue
      }
    }
    let ahead = self.prepare_ahead()
    if timeline.epoch is None {
      self.frame_index = 0
      timeline.epoch = Some(now + ahead)
      tick = 0L
    }
    let base = timeline.epoch.unwrap()
    let due = base +
      @core.timeline_offset_us(tick * (self.rate / 50).to_int64(), self.rate)
    if now + ahead < due {
      @async.sleep(((due - ahead - now + 999L) / 1000L).to_int())
      continue
    }
    // Skip obsolete ticks after a scheduler stall, keeping one shared epoch.
    if now - due > 60000L {
      tick = (now - base) / 20000L
      self.reset_codec()
      self.lanes.clear()
      continue
    }
    let first = timeline.first_frame + tick * (self.rate / 50).to_int64()
    if self.playlist is Some(list) && timeline.frames > 0L {
      let remaining = timeline.frames - first
      if remaining <= self.rate.to_int64() * 12L &&
        self.preview is None &&
        list.successor(true) is Some(_) {
        multi.preload(self, list, group)
      }
      if remaining <= 0L {
        if multi.advance(self, group, due) {
          return
        }
        continue
      }
    }
    let samples = match reader {
      None =>
        if self.track.live is Some(live) {
          live.chunk()
        } else {
          let index = (first / 960L % 5L).to_int()
          let skip = (first % 960L).to_int() * 2
          if skip == 0 {
            tone[index]
          } else {
            tone[index][skip:].to_owned() +
            tone[(index + 1) % 5][:skip].to_owned()
          }
        }
      Some(read) =>
        read(first) catch {
          err => {
            if @async.is_being_cancelled() {
              raise err
            }
            // A failed seek from a previous generation must not stop new audio.
            // Never return local paths or decoder internals through the API.
            if generation == timeline.generation {
              self.apply(Stop, now)
              timeline.read_failed = true
            }
            continue
          }
        }
    }
    // Reading a source can yield to a concurrent transport operation.
    if generation != timeline.generation || self.removed || self.measuring {
      continue
    }
    if self.playlist is Some(_) {
      self.blend(first, samples) catch {
        e => if @async.is_being_cancelled() { raise e }
      }
      if generation != timeline.generation || self.removed {
        continue
      }
    }
    self.publish(now, due + LEAD_US, self.process(samples))
    tick += 1L
    if now + ahead - due >= 20000L && tick % 5L == 0L {
      @async.sleep(1)
    }
  }
}
