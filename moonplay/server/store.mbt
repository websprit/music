///|
/// Adapted from the Rust sender's src/multiroom/store.rs (Apache-2.0).
/// Only explicit group configuration and transport checkpoints cross a restart.
/// Device sessions, transient availability, authentication and output latency
/// are never serialized. This is a moonplay-specific versioned file.
priv struct StateStore {
  path : String
  lock : @fs.File
  input : String
  mut previous : Bytes?
}

///|
#derive(ToJson, FromJson)
priv struct SavedRoom {
  name : String
  members : Array[String]
  file : Bool
  playback_state : String
  frame : Int64
  volume : Int32?
  muted : Bool?
  preserve_volume_offsets : Bool
  pair : Stereo?
  dsp : Json?
  playlist : Playlist?
  selection : Json?
  selected_frame : Int64?
  selected_state : String?
}

///|
#derive(ToJson, FromJson)
priv struct SavedState {
  format : String
  input : String
  revision : Int64
  rooms : Map[String, SavedRoom]
  settings : Map[String, DeviceSettings]?
  trusted : Map[String, Json]?
  equalizers : Map[String, Json]?
  playlists : Map[String, Playlist]?
}

///|
const STATE_LIMIT : Int32 = 1048576

///|
/// A missing path can be created. Refuse to replace directories, symbolic
/// links (including dangling ones), pipes and other non-regular files.
async fn state_exists(path : String) -> Bool {
  let kind = @fs.kind(path, follow_symlink=false) catch {
    @os_error.OSError(_) as err if err.is_ENOENT() => return false
    err => raise err
  }
  guard kind == Regular else { fail("expected a regular moonplay state file") }
  true
}

///|
async fn StateStore::open(
  path : String,
  source_path : String?,
  source : Source?,
) -> StateStore {
  guard !path.trim().is_empty() else { fail("empty moonplay state path") }
  let input = match (source_path, source) {
    (Some(p), Some(s)) if s.input is File(_) =>
      if is_network(p) {
        "network:\{@core.device_hash(p)}:\{s.rate}:\{s.frames}"
      } else {
        let (sec, ns) = @fs.mtime(p)
        let size = @fs.file_size(p)
        let name = @fs.realpath(p)
        "\{s.rate}:\{s.frames}:\{size}:\{sec}:\{ns}:\{name}"
      }
    (None, Some(s)) if s.input is App(id) => id
    (None, None) => "tone"
    _ => fail("missing input")
  }
  let lock_path = path + ".lock"
  ignore(state_exists(lock_path))
  let lock = @fs.open(
    lock_path,
    mode=ReadWrite,
    create_mode=OpenOrCreate,
    permission=0o600,
  )
  errdefer lock.close()
  guard lock.try_lock(Exclusive) else {
    fail("moonplay state is already in use")
  }
  { path, lock, input, previous: None, }
}

///|
/// Release the advisory lock immediately. A subprocess can briefly inherit
/// the descriptor during creation even if it is closed on exec.
fn StateStore::close(self : StateStore) -> Unit {
  self.lock.unlock()
  self.lock.close()
}

///|
fn Playlist::persistable(self : Playlist) -> Playlist {
  { ..self, tracks: self.tracks.map(saved_spec), }
}

///|
fn Multiroom::checkpoint(
  self : Multiroom,
  input : String,
  now : Int64,
) -> SavedState {
  let rooms : Map[String, SavedRoom] = Map([])
  for id, room in self.rooms {
    let t = room.timeline
    rooms[id] = {
      name: room.name,
      members: ordered_ids(room.configured),
      file: if id == "default" {
        self.source is Some(_)
      } else {
        t.frames != 0L && self.source is Some(_)
      },
      playback_state: if room.track.owned ||
        room.track.live is Some(_) ||
        room.track.explicit {
        "stopped"
      } else {
        t.state.label()
      },
      frame: if room.track.owned ||
        room.track.live is Some(_) ||
        room.track.explicit {
        0L
      } else {
        t.position(now)
      },
      volume: room.group_volume,
      muted: room.group_mute,
      preserve_volume_offsets: room.preserve_offsets,
      pair: room.pair,
      dsp: Some(room.dsp_spec),
      playlist: room.playlist.map(list => list.persistable()),
      selection: if room.track.live is None {
        room.track.spec.map(saved_spec)
      } else {
        Track::silence().spec
      },
      selected_frame: Some(t.position(now)),
      selected_state: Some(t.state.label()),
    }
  }
  {
    format: "moonplay-rooms-v1",
    input,
    revision: self.revision,
    rooms,
    settings: Some(self.settings),
    trusted: Some(self.trusted.map((_, dev) => Json(dev))),
    equalizers: Some(self.equalizers),
    playlists: Some(self.playlists.map((_, list) => list.persistable())),
  }
}

///|
fn Multiroom::restore(
  self : Multiroom,
  state : SavedState,
  input : String,
) -> Unit raise {
  guard state.format == "moonplay-rooms-v1" && !state.input.is_empty() else {
    fail("state version or audio input invalid")
  }
  let changed = state.input != input
  if state.playlists is Some(items) {
    for name, list in items {
      ignore(validated_id(name))
      list.validate()
      self.playlists[name] = list
    }
  }
  if state.equalizers is Some(items) {
    for id, value in items {
      ignore(validated_id(id))
      ignore(@dsp.Processor::new(value, 48000, room_eq=true))
      self.equalizers[id] = value
    }
  }
  if state.trusted is Some(items) {
    for id, value in items {
      ignore(validated_id(id))
      // The original state format only persisted explicitly granted native IDs.
      let record : Json = match value {
        String(name) => { "name": Json(name), "trust_level": "native" }
        { "name": String(_), "trust_level": String(level), .. } if level
          is ("native" | "readonly" | "player-only") => value
        _ => fail("invalid trusted device")
      }
      self.trusted[id] = TrustedDevice::parse(id, record)
    }
  }
  if state.settings is Some(items) {
    for id, settings in items {
      ignore(validated_id(id))
      settings.check()
      self.settings[id] = settings
    }
  }
  guard state.revision >= 0L &&
    state.revision < 9223372036854775807L &&
    state.rooms.length() <= 64 &&
    state.rooms.contains("default") else {
    fail("invalid group state")
  }
  let members : Map[String, Bool] = Map([])
  for id, saved in state.rooms {
    guard validated_id(id) == id &&
      !saved.name.trim().is_empty() &&
      saved.name.trim() == saved.name &&
      @utf8.encode(saved.name).length() <= 256 else {
      fail("invalid group identity")
    }
    guard (state.input != "tone" || !saved.file) &&
      (id != "default" || saved.file == (state.input != "tone")) else {
      fail("invalid group input")
    }
    let room = if id == "default" {
      self.default_room
    } else {
      Room::new(
        id,
        saved.name,
        self.origin,
        if saved.file {
          self.source
        } else {
          None
        },
      )
    }
    let t = room.timeline
    guard saved.frame >= 0L &&
      (if saved.file && !changed {
        saved.frame <= t.frames
      } else {
        saved.frame <= 1000000000000000L
      }) else {
      fail("invalid group position")
    }
    t.state = match saved.playback_state {
      "playing" => Playing
      "paused" => Paused
      "stopped" => Stopped
      _ => fail("invalid group state")
    }
    t.first_frame = if changed && (saved.file || id == "default") {
      0L
    } else {
      saved.frame
    }
    if changed && saved.file && self.source is None {
      t.state = Stopped
    }
    if saved.volume is Some(volume) && (volume < 0 || volume > 100) {
      fail("invalid group volume")
    }
    room.name = saved.name
    room.group_volume = saved.volume
    room.group_mute = saved.muted
    room.preserve_offsets = saved.preserve_volume_offsets
    if saved.dsp is Some(spec) {
      room.prepare_dsp({ "dsp": spec })
    }
    if saved.playlist is Some(list) {
      list.validate()
    }
    for speaker_id in saved.members {
      guard validated_id(speaker_id) == speaker_id &&
        !members.contains(speaker_id) else {
        fail("invalid or duplicate group member")
      }
      members[speaker_id] = true
      room.configured[speaker_id] = true
    }
    if saved.pair is Some(pair) {
      guard pair.valid_for(room) else { fail("invalid saved stereo pair") }
      room.pair = Some(pair)
    }
    self.rooms[id] = room
  }
  self.revision = state.revision
}

///|
async fn StateStore::read(self : StateStore) -> Bytes? {
  guard state_exists(self.path) else { return None }
  let file = @fs.open(self.path, mode=ReadOnly)
  defer file.close()
  let size = file.size()
  guard size > 0L && size <= STATE_LIMIT.to_int64() else {
    fail("invalid moonplay state file size")
  }
  Some(file.read_exactly_at(size.to_int(), position=0L))
}

///|
async fn StateStore::load(
  self : StateStore,
  source : Source?,
  origin : Int64,
) -> Multiroom {
  let multi = Multiroom::new(source, origin, store=self)
  guard self.read() is Some(data) else { return multi }
  let state : SavedState = @json.from_json(
    @json.parse(@utf8.decode(data), reject_duplicate_keys=true),
  )
  multi.restore(state, self.input)
  self.previous = Some(data)
  multi.saved_selections = Some(state.rooms)
  multi
}

///|
/// Never truncate an existing file. A failed write or rename leaves the last
/// committed revision intact. The lock lives on a separate stable inode.
async fn StateStore::save(
  self : StateStore,
  next : Multiroom,
  now : Int64,
) -> Unit {
  let data = @utf8.encode(
    Json(next.checkpoint(self.input, now)).stringify() + "\n",
  )
  guard data.length() <= STATE_LIMIT else { fail("moonplay state too large") }
  let tmp = "\{self.path}.\{@transport.now_us()}.tmp"
  let file = @fs.create(tmp, allow_existing=false, permission=0o600)
  errdefer @fs.remove(tmp, allow_missing=true)
  {
    defer file.close()
    file.write(data)
    file.sync()
  }
  // The advisory lock excludes other moonplay writers. Detect accidental
  // edits by unrelated programs before replacing an existing snapshot.
  guard self.read() == self.previous else {
    fail("state changed outside moonplay")
  }
  @fs.rename(tmp, self.path, replace=self.previous is Some(_))
  self.previous = Some(data)
}
