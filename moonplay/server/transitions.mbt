///|
/// Keep at most the next track open for each room. The loader uses an
/// independent media context so a cancelled transaction never closes it.
priv struct Preview {
  index : Int32
  mut track : Track?
  mut read : (async (Int64) -> Array[Int32])?
  mut cancelled : Bool
  mut failed : Bool
  mut consumed : Int64
  mut reading : Bool
  mut converter : Resampler?
  mut pending : Array[Int32]
  mut read_from : Int64
  mut output_pos : Int64
}

///|
async fn Preview::close(self : Preview) -> Unit nocancel {
  self.cancelled = true
  if self.track is Some(track) && !self.reading {
    self.track = None
    track.dispose()
  }
}

///|
fn Room::clear_preview(self : Room, group : @async.TaskGroup[Unit]) -> Unit {
  if self.preview is Some(preview) {
    self.preview = None
    preview.cancelled = true
    group.spawn_bg(() => preview.close())
  }
}

///|
fn Multiroom::preload(
  self : Multiroom,
  room : Room,
  list : Playlist,
  group : @async.TaskGroup[Unit],
) -> Unit {
  guard list.successor(true) is Some(index) else { return }
  let p : Preview = {
    index,
    track: None,
    read: None,
    cancelled: false,
    failed: false,
    consumed: 0L,
    reading: false,
    converter: None,
    pending: [],
    read_from: 0L,
    output_pos: 0L,
  }
  room.preview = Some(p)
  let loader = { ..self.media, pending: [], }
  group.spawn_bg(no_wait=true, () => {
    let track = loader.resolve(list.tracks[index], self.source) catch {
      e => {
        if @async.is_being_cancelled() {
          raise e
        }
        p.failed = true
        return
      }
    }
    if p.cancelled {
      track.dispose()
      return
    }
    p.track = Some(track)
    if track.source is Some(src) {
      p.read = Some((src.reader)())
    } else {
      p.failed = true
    }
  })
}

///|
/// Keep the second reader in its native frame domain. Carry both the sinc
/// history and any fractional packet across successive overlap windows.
async fn Preview::mix_input(
  self : Preview,
  src : Source,
  rate : Int32,
  read : async (Int64) -> Array[Int32],
  offset : Int64,
  count : Int32,
) -> Array[Int32] {
  let input = src.rate.to_int64()
  let output = rate.to_int64()
  if self.converter is None || self.output_pos != offset {
    let lane = Resampler::new(src.rate, rate, 2)
    if src.rate != rate {
      lane.index = 16
      lane.phase = (offset * input % output).to_int()
    }
    self.read_from = offset * input / output
    self.converter = Some(lane)
    self.pending = []
  }
  let lane = self.converter.unwrap()
  let need = count * 2
  while self.pending.length() < need {
    let samples = read(self.read_from)
    if self.cancelled {
      return []
    }
    guard !samples.is_empty() else { fail("empty preview") }
    self.pending.append(lane.process(samples))
    self.read_from += (samples.length() / 2).to_int64()
  }
  let result = self.pending[:need].to_owned()
  self.pending = self.pending[need:].to_owned()
  self.output_pos = offset + count.to_int64()
  self.consumed = ((self.output_pos * input + output / 2L) / output).min(
    src.frames,
  )
  result
}

///|
/// Blend at the source rate. A partial final packet is filled from the next
/// reader, and the new timeline skips precisely those already-mixed samples.
async fn Room::blend(self : Room, first : Int64, pcm : Array[Int32]) -> Unit {
  let count = pcm.length() / 2
  let remaining = (self.timeline.frames - first).max(0L)
  let ms = if self.processor is Some(proc) { proc.crossfade_ms } else { 0 }
  let max_fade = (ms.to_int64() * self.rate.to_int64() / 1000L).min(
    self.timeline.frames,
  )
  if remaining >= max_fade + count.to_int64() {
    return
  }
  guard self.preview is Some(p) &&
    p.track is Some(track) &&
    track.source is Some(src) &&
    p.read is Some(read) else {
    if remaining < count.to_int64() {
      for i in (remaining.to_int() * 2)..<pcm.length() {
        pcm[i] = 0
      }
    }
    return
  }
  let fade = max_fade.min(
    src.frames.min(ms.to_int64() * src.rate.to_int64() / 500L) *
    self.rate.to_int64() /
    src.rate.to_int64() /
    2L,
  )
  let offset = (fade - remaining).max(0L)
  let begin = (remaining - fade).max(0L).to_int()
  if begin >= count {
    return
  }
  p.reading = true
  defer {
    p.reading = false
    if p.cancelled {
      p.close()
    }
  }
  let generation = self.timeline.generation
  let next = p.mix_input(src, self.rate, read, offset, count - begin) catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      if remaining < count.to_int64() {
        for i in (remaining.to_int() * 2)..<pcm.length() {
          pcm[i] = 0
        }
      }
      p.output_pos = -1L
      return
    }
  }
  if p.cancelled {
    return
  }
  if generation != self.timeline.generation {
    p.output_pos = -1L
    p.consumed = 0L
    return
  }
  for i in begin..<count {
    let t = if fade == 0L {
      1.0
    } else {
      ((offset + (i - begin).to_int64()).to_double() / fade.to_double()).min(
        1.0,
      )
    }
    let a = @math.cos(t * @math.PI * 0.5)
    let b = @math.sin(t * @math.PI * 0.5)
    for ch in 0..<2 {
      let pos = 2 * i + ch
      pcm[pos] = round_sample(
        pcm[pos].to_double() * a + next[2 * (i - begin) + ch].to_double() * b,
      )
    }
  }
}

///|
async fn Multiroom::advance(
  self : Multiroom,
  room : Room,
  group : @async.TaskGroup[Unit],
  due : Int64,
) -> Bool {
  guard room.preview is Some(p) else {
    @async.sleep(5)
    return false
  }
  if p.failed {
    room.apply(Stop, @transport.now_us() - self.origin)
    room.timeline.read_failed = true
    room.clear_preview(group)
    return false
  }
  if p.track is None {
    @async.sleep(5)
    return false
  }
  let rev = self.revision
  ignore(
    self.change(
      Advance(room.id),
      { "due": @core.time_number(due) },
      Some(rev),
      group,
    ),
  ) catch {
    StaleRevision | BusyRoom => return false
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      room.apply(Stop, @transport.now_us() - self.origin)
      room.timeline.read_failed = true
      return false
    }
  }
  true
}

///|
/// No stream/clear during automatic advancement. The preceding packets are
/// already in flight. Continue using the negotiated output format and PTS.
fn Multiroom::prepare_advance(
  self : Multiroom,
  next : Multiroom,
  id : String,
  value : Json,
  group : @async.TaskGroup[Unit],
) -> ((Int64) -> Unit) raise {
  let live = self.lookup(id)
  let room = next.lookup(id)
  guard value is Object(fields) &&
    live.playlist is Some(list) &&
    live.preview is Some(p) &&
    list.successor(true) == Some(p.index) &&
    p.track is Some(track) &&
    !p.cancelled else {
    raise StaleRevision
  }
  let event : @core.Message = { kind: "advance", payload: fields, }
  let due = event.time("due")
  room.playlist = Some({ ..list, current_index: p.index, })
  room.select(track)
  room.timeline.first_frame = p.consumed.min(room.timeline.frames)
  room.timeline.epoch = Some(due)
  room.timeline.ahead = live.timeline.ahead
  room.prepare_dsp({})
  sent => {
    let previous = live.track
    live.preview = None
    p.track = None
    group.spawn_bg(() => previous.dispose())
    if room.rate != live.rate {
      live.lanes.clear()
    }
    live.rate = room.rate
    live.app_input = room.app_input
    live.track = room.track
    live.playlist = room.playlist
    live.timeline = room.timeline
    live.timeline.epoch = Some(due.max(sent - self.origin - 20000L))
    live.adopt_dsp(room, false)
    live.broadcast_metadata()
    self.start_room(live, group)
  }
}

///|
/// A missing removable disk or an expired origin never prevents the host
/// from starting. Keep the room stopped, expose the error and retain its list.
async fn Multiroom::reopen(self : Multiroom) -> Unit {
  guard self.saved_selections is Some(saved) else { return }
  self.saved_selections = None
  for id, item in saved {
    let room = self.lookup(id)
    room.playlist = item.playlist
    guard item.selection is Some(spec) else { continue }
    if spec is { "kind": "none", .. } {
      room.select(Track::silence())
      room.timeline.state = Stopped
      continue
    }
    let loader = { ..self.media, pending: [], }
    let track = loader.resolve(spec, self.source) catch {
      e => {
        if @async.is_being_cancelled() {
          raise e
        }
        room.select({ ..Track::silence(), spec: Some(spec), })
        room.timeline.state = Stopped
        room.timeline.read_failed = true
        continue
      }
    }
    room.select(track)
    room.prepare_dsp({})
    let pos = item.selected_frame.unwrap_or(0L)
    room.timeline.first_frame = if pos >= 0L && pos <= room.timeline.frames {
      pos
    } else {
      0L
    }
    room.timeline.state = match item.selected_state {
      Some("playing") => Playing
      Some("paused") => Paused
      _ => Stopped
    }
  }
}
