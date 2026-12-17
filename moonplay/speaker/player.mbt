///|
/// Counts reflect PCM actually delivered to the sink, including both channels
/// in one frame. The first and last timestamps use the server's clock.
pub(all) struct Report {
  retries : Int32
  chunks : Int32
  frames : Int64
  bytes : Int64
  first_pts_us : Int64
  last_pts_us : Int64
  dropped : Int32
  late : Int32
  late_kept : Int32
  max_late_us : Int64
  out_of_order : Int32
  queue_overruns : Int32
  no_clock : Int32
  playout_cuts : Int32
  udp_samples : Int32
  ws_samples : Int32
  correction_ppm : Double
  hard_adjustments : Int32
  concealed : Int32
}

///|
priv struct Queued {
  format : @core.AudioFormat
  frame : @core.Frame
  frames : Int32
  generation : Int32
}

///|
priv struct Player {
  queue : @aqueue.Queue[Queued?]
  mut sync : Sync
  output : @render.Output
  mut format : @core.AudioFormat?
  mut mono : Bool
  mut decoder : @opus.Decoder?
  mut flac : @flac.Stream?
  mut generation : Int32
  mut queued_bytes : Int32
  mut last_pts : Int64?
  keep_late : Bool
  mut late : Int32
  mut late_kept : Int32
  mut max_late_us : Int64
  mut out_of_order : Int32
  mut queue_overruns : Int32
  mut no_clock : Int32
  mut playout_cuts : Int32
  mut started : Bool
  playout : Playout?
  mut adaptive : Adaptive?
  mut host : Device?
  mut request_focus : (() -> Bool)?
  mut controls : Bool
  mut last_sender : String?
  mut room_eq : Json
  mut eq : @dsp.Processor?
  mut concealed : Int32
}

///|
fn Player::new(playout? : Playout, keep_late~ : Bool = false) -> Player {
  {
    playout,
    adaptive: None,
    host: None,
    request_focus: None,
    controls: false,
    last_sender: None,
    room_eq: {},
    eq: None,
    concealed: 0,
    queue: @aqueue.Queue(kind=Blocking(256)),
    sync: Sync::new(),
    output: @render.Output::new(),
    format: None,
    mono: false,
    decoder: None,
    flac: None,
    generation: 0,
    queued_bytes: 0,
    last_pts: None,
    keep_late,
    late: 0,
    late_kept: 0,
    max_late_us: 0L,
    out_of_order: 0,
    queue_overruns: 0,
    no_clock: 0,
    playout_cuts: 0,
    started: false,
  }
}

///|
fn Player::clear(self : Player) -> Unit raise {
  if self.playout is Some(p) && self.adaptive is Some(_) {
    (p.flush)() catch {
      err => raise OutputFailed(err)
    }
  }
  self.adaptive = None
  self.started = false
  self.generation += 1
  self.last_pts = None
  self.queued_bytes = 0
  if self.decoder is Some(_) {
    guard @opus.Decoder::new() is Some(decoder) else {
      fail("Opus decoder unavailable")
    }
    self.decoder = Some(decoder)
  }
  while self.queue.try_get() is Some(_) {
    ()
  }
}

///|
fn Player::enqueue(self : Player, frame : @core.Frame) -> Unit raise {
  if frame.kind != @core.AUDIO_CHUNK {
    if self.host is Some(host) {
      (host.on_data)(frame)
    }
    return
  }
  if self.output.lost {
    return
  }
  guard self.format is Some(format) else { fail("audio before stream/start") }
  if !@clock.valid_time(frame.timestamp_us) {
    fail("invalid audio timestamp")
  }
  if self.last_pts is Some(last) && frame.timestamp_us <= last {
    self.out_of_order += 1
    return
  }
  let frame : @core.Frame = if self.decoder is Some(decoder) {
    if self.last_pts is Some(last) && !self.keep_late {
      let gap = frame.timestamp_us - last
      if gap is (40000L | 60000L) {
        for i in 1..<(gap / 20000L).to_int() {
          let fill : @core.Frame = {
            ..frame,
            timestamp_us: last + i.to_int64() * 20000L,
            payload: decoder.conceal()[:],
          }
          self.queue_pcm(format, fill)
          self.concealed += 1
        }
      }
    }
    { ..frame, payload: decoder.decode(frame.payload)[:], }
  } else if self.flac is Some(stream) {
    { ..frame, payload: stream.decode(frame.payload)[:], }
  } else if self.mono {
    let width = format.bit_depth / 8
    guard frame.payload.length() > 0 &&
      frame.payload.length() % width == 0 &&
      frame.payload.length() <= 524288 else {
      fail("invalid mono PCM")
    }
    let samples = Bytes::makei(frame.payload.length() * 2, i => {
      frame.payload[i / (2 * width) * width + i % width]
    })
    { ..frame, payload: samples[:], }
  } else {
    frame
  }
  self.queue_pcm(format, frame)
}

///|
fn Player::queue_pcm(
  self : Player,
  format : @core.AudioFormat,
  frame : @core.Frame,
) -> Unit raise {
  let frames = format.pcm_frames(frame.payload)
  let item : Queued = { format, frame, frames, generation: self.generation, }
  if frame.payload.length() > 1048576 - self.queued_bytes ||
    !self.queue.try_put(Some(item)) {
    self.queue_overruns += 1
    return
  }
  self.last_pts = Some(frame.timestamp_us)
  self.queued_bytes += frame.payload.length()
}

///|
/// Recheck both the stream generation and clock after each bounded sleep.
/// A seek invalidates even the packet that the sink is waiting to play.
async fn Player::wait_due(self : Player, item : Queued) -> Bool {
  let start = @transport.now_us()
  for ;; {
    if item.generation != self.generation {
      return false
    }
    let now = @transport.now_us()
    if now - start > 12000000L {
      raise ClockTimeout
    }
    guard self.sync.current(now) is Some(clock) else {
      @async.sleep(5)
      continue
    }
    let delay = item.frame.timestamp_us -
      self.output.advance_us() -
      clock.server_time(now)
    let lead = if self.playout is Some(p) { p.lead_us } else { 0L }
    if delay <= lead {
      // Measure lateness against presentation, not the optional DAC prefill.
      self.max_late_us = self.max_late_us.max(-delay)
      return delay >
        -@core.timeline_offset_us(
          item.frames.to_int64(),
          item.format.sample_rate,
        )
    }
    @async.sleep(((delay - lead + 999L) / 1000L).min(20L).to_int())
  }
}

///|
async fn Player::play(
  self : Player,
  limit : Int32,
  progress : Progress,
  on_pcm : async (@core.AudioFormat, @core.Frame) -> Unit,
) -> Report {
  let mut end_pts = 0L
  let mut correction_ppm = 0.0
  while limit == 0 || progress.chunks < limit {
    guard self.queue.get() is Some(item) else { break }
    let play = self.wait_due(item)
    if item.generation != self.generation {
      continue
    }
    self.queued_bytes -= item.frame.payload.length()
    if !play {
      if self.keep_late {
        self.late_kept += 1
      } else {
        self.late += 1
        continue
      }
    }
    let rendered = self.output.render(
      self.equalize(item.frame, item.format.bit_depth),
      item.format.bit_depth,
    )
    let data = if self.playout is Some(p) {
      let adaptive = match self.adaptive {
        Some(a) => a
        None => {
          let a = Adaptive::new(item.format)
          self.adaptive = Some(a)
          a
        }
      }
      let queued = (p.queued_frames)()
      let now = @transport.now_us()
      guard self.sync.current(now) is Some(clock) else {
        self.no_clock += 1
        continue
      }
      let ahead = rendered.timestamp_us -
        self.output.advance_us() -
        clock.server_time(now)
      let previous = adaptive.discontinuities
      let data = adaptive.render(rendered.payload, ahead, queued, now)
      progress.hard_adjustments += adaptive.discontinuities - previous
      correction_ppm = adaptive.drift.ppm
      data[:]
    } else {
      rendered.payload
    }
    if data.length() == 0 {
      self.playout_cuts += 1
      continue
    }
    on_pcm(item.format, { ..rendered, payload: data, })
    if item.generation == self.generation {
      self.started = true
    }
    if progress.chunks == 0 {
      progress.first = item.frame.timestamp_us
    }
    progress.chunks += 1
    progress.frames += item.format.pcm_frames(data).to_int64()
    progress.bytes += data.length().to_int64()
    progress.last = item.frame.timestamp_us
    end_pts = progress.last +
      @core.timeline_offset_us(item.frames.to_int64(), item.format.sample_rate)
  }
  if self.adaptive is Some(a) && a.primed {
    let tail = a.converter.drain(a.format.bit_depth / 8, a.drift.ppm)
    if tail.length() > 0 {
      let n = a.format.pcm_frames(tail).to_int64()
      on_pcm(a.format, {
        kind: @core.AUDIO_CHUNK,
        timestamp_us: end_pts -
        @core.timeline_offset_us(n, a.format.sample_rate),
        payload: tail[:],
      })
      progress.bytes += tail.length().to_int64()
      progress.frames += n
    }
  }
  {
    retries: progress.retries,
    chunks: progress.chunks,
    frames: progress.frames,
    bytes: progress.bytes,
    first_pts_us: progress.first,
    last_pts_us: progress.last,
    correction_ppm,
    hard_adjustments: progress.hard_adjustments,
    concealed: self.concealed,
    dropped: self.late +
    self.out_of_order +
    self.queue_overruns +
    self.no_clock +
    self.playout_cuts,
    late: self.late,
    late_kept: self.late_kept,
    max_late_us: self.max_late_us,
    out_of_order: self.out_of_order,
    queue_overruns: self.queue_overruns,
    no_clock: self.no_clock,
    playout_cuts: self.playout_cuts,
    udp_samples: progress.udp_samples + self.sync.udp_samples,
    ws_samples: progress.ws_samples + self.sync.ws_samples,
  }
}
