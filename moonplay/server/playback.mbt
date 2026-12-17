///|
const LEAD_US : Int64 = 600000L

///|
#derive(Eq)
priv enum Playback {
  Playing
  Paused
  Stopped
}

///|
fn Playback::label(self : Playback) -> String {
  match self {
    Playing => "playing"
    Paused => "paused"
    Stopped => "stopped"
  }
}

///|
priv enum TransportCommand {
  Play
  Pause
  Stop
  Seek(Int64, Bool)
}

///|
fn TransportCommand::decode(value : Json) -> TransportCommand raise {
  guard value is Object(fields) else { fail("expected group control object") }
  match value {
    { "command": "play", .. } if fields.length() == 1 => Play
    { "command": "pause", .. } if fields.length() == 1 => Pause
    { "command": "stop", .. } if fields.length() == 1 => Stop
    { "command": String(cmd), "position_ms": _, .. } if fields.length() == 2 &&
      (cmd == "seek" || cmd == "seek_relative") => {
      let message : @core.Message = { kind: cmd, payload: fields, }
      Seek(message.time("position_ms"), cmd == "seek_relative")
    }
    _ => fail("invalid group control")
  }
}

///|
/// The source cursor is independent of server presentation timestamps. The
/// first frame at the new cursor is due LEAD_US after the next start/seek.
priv struct Timeline {
  rate : Int64
  frames : Int64
  mut state : Playback
  mut first_frame : Int64
  mut ahead : Int64
  mut epoch : Int64?
  mut generation : Int32
  mut read_failed : Bool
}

///|
fn Timeline::new(rate : Int32, frames : Int64) -> Timeline {
  {
    rate: rate.to_int64(),
    frames,
    state: Playing,
    first_frame: 0L,
    ahead: 0L,
    epoch: None,
    generation: 0,
    read_failed: false,
  }
}

///|
fn Timeline::duration_ms(self : Timeline) -> Int64 {
  (self.frames * 1000L + self.rate - 1L) / self.rate
}

///|
fn Timeline::position(self : Timeline, now : Int64) -> Int64 {
  guard self.epoch is Some(base) else { return self.first_frame }
  let elapsed = (now - base - LEAD_US).max(0L)
  let delta = elapsed / 1000000L * self.rate +
    elapsed % 1000000L * self.rate / 1000000L
  let frame = self.first_frame + delta
  if self.frames > 0L {
    frame % self.frames
  } else {
    frame
  }
}

///|
fn Timeline::position_ms(self : Timeline, now : Int64) -> Int64 {
  self.position(now) * 1000L / self.rate
}

///|
fn Timeline::restart(self : Timeline, frame : Int64) -> Unit {
  self.generation += 1
  self.read_failed = false
  self.first_frame = frame
  self.epoch = None
  self.ahead = 0L
}

///|
/// Return false for repeated play/pause commands. Negative and out-of-range
/// seeks clamp to track boundaries before arithmetic, including Int64 limits.
fn Timeline::apply(
  self : Timeline,
  cmd : TransportCommand,
  now : Int64,
) -> Bool raise {
  match cmd {
    Play => {
      if self.state == Playing {
        return false
      }
      self.state = Playing
      self.restart(self.first_frame)
    }
    Pause => {
      if self.state == Paused {
        return false
      }
      self.restart(self.position(now))
      self.state = Paused
    }
    Stop => {
      if self.state == Stopped && self.first_frame == 0L {
        return false
      }
      self.restart(0L)
      self.state = Stopped
    }
    Seek(ms, relative) => {
      guard self.frames > 0L else { fail("the current source cannot seek") }
      let end = self.duration_ms()
      let origin = if relative { self.position_ms(now) } else { 0L }
      let target = origin + ms.clamp(min=-origin, max=end - origin)
      self.restart(((target * self.rate + 999L) / 1000L).min(self.frames))
    }
  }
  true
}

///|
fn Player::start_stream(self : Player) -> Unit {
  let msg = start_message(self.format, self.role) catch {
    _ => return self.stop()
  }
  self.send_control(msg)
}

///|
fn Player::send_control(self : Player, msg : @core.Message) -> Unit {
  if !self.closed &&
    !(self.out.try_put(Text(msg.encode())) catch { _ => false }) {
    self.stop()
  }
}

///|
fn Player::flush(self : Player) -> Unit {
  self.generation += 1
  self.waiting.clear()
  self.tracker.entries.clear()
  self.tracker.bytes = 0
  self.tracker.duration_us = 0L
  self.drops = 0
}

///|
fn Room::apply(
  self : Room,
  command : TransportCommand,
  now : Int64,
) -> Unit raise {
  let old = self.timeline.state
  if !self.timeline.apply(command, now) {
    return
  }
  self.announce_change(old)
}

///|
fn Room::announce_change(self : Room, old : Playback) -> Unit {
  let state = self.timeline.state
  if self.preview is Some(p) {
    p.consumed = 0L
    p.output_pos = -1L
  }
  self.lanes.clear()
  self.reset_codec()
  for _, p in self.players {
    if p.closed {
      continue
    }
    p.flush()
    if old != state {
      p.send_control(self.group_message())
    }
    if !p.audio() {
      continue
    }
    if old == Playing {
      p.send_control({ kind: "stream/clear", payload: { "roles": ["player"] }, })
      if state != Playing {
        p.send_control({ kind: "stream/end", payload: { "roles": ["player"] }, })
      }
    } else if state == Playing {
      p.start_stream()
    }
  }
}

///|
fn Room::group_snapshot(
  self : Room,
  now : Int64,
  settings~ : Map[String, DeviceSettings] = Map([]),
) -> Json {
  let members = self.configured.copy()
  for id, p in self.players {
    if !p.closed {
      members[id] = true
    }
  }
  let ids = ordered_ids(members)
  let (volume, muted) = self.levels()
  let timeline = self.timeline
  let (position, duration) = self.progress(now)
  {
    "id": Json(self.id),
    "name": Json(self.name),
    "source": self.track.public_spec(),
    "current_metadata": self.track.metadata,
    "artwork_id": if self.track.artwork is Some(cover) {
      Json(cover.id)
    } else {
      Json::null()
    },
    "artwork_url": if self.track.artwork is Some(_) {
      Json("/api/v1/groups/" + @percent.encode(self.id) + "/artwork")
    } else {
      Json::null()
    },
    "calibrating": Json(self.measuring),
    "live": if self.track.live is Some(live) {
      live.info()
    } else {
      Json::null()
    },
    "members": Json(ids),
    "stereo_pair": self.stereo_status(ids, settings),
    "dsp": self.dsp_spec,
    "playlist": if self.playlist is Some(list) {
      list.public_list()
    } else {
      Json::null()
    },
    "volume": Json(volume),
    "muted": Json(muted),
    "preserve_volume_offsets": Json(self.preserve_offsets),
    "playback_state": Json(timeline.state.label()),
    "position_ms": @core.time_number(position),
    "duration_ms": @core.time_number(duration),
    "seekable": Json(timeline.frames > 0L),
    "source_error": if timeline.read_failed {
      Json::string("read_failed")
    } else {
      Json::null()
    },
    "play_ahead_ms": @core.time_number(
      (LEAD_US + timeline.ahead + 999L) / 1000L,
    ),
  }
}
