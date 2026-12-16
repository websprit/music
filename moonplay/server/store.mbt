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
}

///|
#derive(ToJson, FromJson)
priv struct SavedState {
  format : String
  input : String
  revision : Int64
  rooms : Map[String, SavedRoom]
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
    (Some(p), Some(s)) if s.input is File(file) => {
      let (sec, ns) = file.mtime()
      let size = file.size()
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
      file: t.frames != 0L,
      playback_state: t.state.label(),
      frame: t.position(now),
      volume: room.group_volume,
      muted: room.group_mute,
      preserve_volume_offsets: room.preserve_offsets,
    }
  }
  { format: "moonplay-rooms-v1", input, revision: self.revision, rooms, }
}

///|
fn Multiroom::restore(
  self : Multiroom,
  state : SavedState,
  input : String,
) -> Unit raise {
  guard state.format == "moonplay-rooms-v1" && state.input == input else {
    fail("state version or audio input mismatch")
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
    guard (!saved.file || self.source is Some(_)) &&
      (id != "default" || saved.file == (self.source is Some(_))) else {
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
      (if saved.file {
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
    t.first_frame = saved.frame
    if saved.volume is Some(volume) && (volume < 0 || volume > 100) {
      fail("invalid group volume")
    }
    room.name = saved.name
    room.group_volume = saved.volume
    room.group_mute = saved.muted
    room.preserve_offsets = saved.preserve_volume_offsets
    for speaker_id in saved.members {
      guard validated_id(speaker_id) == speaker_id &&
        !members.contains(speaker_id) else {
        fail("invalid or duplicate group member")
      }
      members[speaker_id] = true
      room.configured[speaker_id] = true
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
