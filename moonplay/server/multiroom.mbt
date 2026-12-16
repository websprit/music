///|
/// Rooms share the monotonic origin and one UDP responder. A socket belongs
/// to exactly one room, even while the user moves it during playback.
priv struct Multiroom {
  origin : Int64
  source : Source?
  default_room : Room
  rooms : Map[String, Room]
  mut revision : Int64
  writes : @async.Mutex
  store : StateStore?
}

///|
fn Room::new(
  id : String,
  name : String,
  origin : Int64,
  source : Source?,
) -> Room {
  let rate = if source is Some(s) { s.rate } else { 48000 }
  let frames = if source is Some(s) { s.frames } else { 0L }
  {
    id,
    name,
    origin,
    rate,
    app_input: source is Some({ input: App(_), .. }),
    timeline: Timeline::new(rate, frames),
    players: Map([]),
    configured: Map([]),
    removed: false,
    lanes: Map([]),
    group_volume: None,
    group_mute: None,
    preserve_offsets: false,
    encoder: @opus.Encoder::new(),
    opus_active: false,
    frame_index: 0,
  }
}

///|
fn Multiroom::new(
  source : Source?,
  origin : Int64,
  store? : StateStore,
) -> Multiroom {
  let main = Room::new("default", "moonplay", origin, source)
  {
    origin,
    source,
    default_room: main,
    rooms: { "default": main },
    revision: 0L,
    writes: @async.Mutex(),
    store,
  }
}

///|
fn Multiroom::room_for(self : Multiroom, id : String) -> Room {
  for _, r in self.rooms {
    if r.configured.contains(id) || r.players.contains(id) {
      return r
    }
  }
  self.default_room
}

///|
fn Multiroom::player(self : Multiroom, id : String) -> Player? {
  self.room_for(id).players.get(id)
}

///|
fn Multiroom::disconnect(self : Multiroom, id : String) -> Unit {
  self.room_for(id).players.remove(id)
}

///|
fn Multiroom::snapshot(self : Multiroom, now : Int64) -> Json {
  let speakers : Map[String, Json] = Map([])
  let groups : Map[String, Json] = Map([])
  for id, room in self.rooms {
    groups[id] = room.group_snapshot(now)
    if room.speaker_snapshot() is Object(items) {
      for key, entry in items {
        speakers[key] = entry
      }
    }
  }
  {
    "revision": @core.time_number(self.revision),
    "speakers": Json::object(speakers),
    "groups": Json::object(groups),
    "default_group_id": "default",
  }
}

///|
/// Never send a terminal stream/end during a transfer into a playing group.
/// The receiver must clear any already buffered PCM and reset its decoder.
fn Multiroom::move_player(
  self : Multiroom,
  id : String,
  dest : Room,
  sent : Int64,
) -> Unit {
  let prev = self.room_for(id)
  if prev.id == dest.id {
    dest.configured[id] = true
    return
  }
  prev.configured.remove(id)
  dest.configured[id] = true
  guard prev.players.get(id) is Some(p) else { return }
  prev.players.remove(id)
  dest.players[id] = p
  p.flush()
  p.send_control(dest.group_message())
  if prev.timeline.state == Playing {
    p.send_control({ kind: "stream/clear", payload: { "roles": ["player"] }, })
  }
  dest.push_settings(p, sent)
  if dest.timeline.state == Playing {
    p.start_stream()
  } else if prev.timeline.state == Playing {
    p.send_control({ kind: "stream/end", payload: { "roles": ["player"] }, })
  }
}

///|
fn Multiroom::replace_members(
  self : Multiroom,
  dest : Room,
  ids : Map[String, Bool],
  sent : Int64,
) -> Unit {
  // Collect existing entries before moving them. A transfer changes both
  // room maps synchronously, without yielding to the audio scheduler.
  let previous = dest.configured.copy()
  for id, _ in dest.players {
    previous[id] = true
  }
  for id, _ in previous {
    if !ids.contains(id) {
      if dest.id == "default" {
        dest.configured.remove(id)
      } else {
        self.move_player(id, self.default_room, sent)
      }
    }
  }
  for id, _ in ids {
    self.move_player(id, dest, sent)
  }
}

///|
fn validated_id(raw : String) -> String raise {
  let id = raw.trim().to_owned()
  guard !id.is_empty() && @utf8.encode(id).length() <= 128 else {
    fail("invalid id")
  }
  id
}

///|
fn validate_members(value : Json) -> Map[String, Bool] raise {
  let members : Array[String] = @json.from_json(value)
  let ids : Map[String, Bool] = Map([])
  for raw in members {
    let id = validated_id(raw)
    guard !ids.contains(id) else { fail("duplicate member") }
    ids[id] = true
  }
  ids
}

///|
fn update_group(
  room : Room,
  fields : Map[String, Json],
  now : Int64,
) -> Unit raise {
  let name : String = @json.from_json(
    fields.get_or_default("name", Json(room.name)),
  )
  guard @utf8.encode(name).length() <= 256 else { fail("name too long") }
  let action : TransportCommand? = match fields.get("playback_state") {
    None => None
    Some("playing") => Some(Play)
    Some("paused") => Some(Pause)
    Some("stopped") => Some(Stop)
    _ => fail("invalid playback state")
  }
  let offsets : Bool = @json.from_json(
    fields.get_or_default(
      "preserve_volume_offsets",
      Json(room.preserve_offsets),
    ),
  )
  room.preserve_offsets = offsets
  room.name = if name.trim().is_empty() {
    room.id
  } else {
    name.trim().to_owned()
  }
  if action is Some(cmd) {
    ignore(room.timeline.apply(cmd, now))
  }
}

///|
priv suberror GroupError {
  GroupConflict
  MissingGroup
  StaleRevision
  SaveFailed
}

///|
fn Multiroom::lookup(self : Multiroom, id : String) -> Room raise {
  guard self.rooms.get(id) is Some(room) else { raise MissingGroup }
  room
}

///|
/// Only the host-selected input or the built-in test tone can be selected
/// over HTTP. All input is validated before mutating an active group.
fn Multiroom::create_group(
  self : Multiroom,
  fields : Map[String, Json],
  now : Int64,
) -> Room raise {
  for key, _ in fields {
    guard key
      is ("id"
      | "name"
      | "playback_state"
      | "members"
      | "source"
      | "preserve_volume_offsets") else {
      fail("unsupported group field")
    }
  }
  let id = validated_id(@json.from_json(fields.get_or_default("id", "")))
  if self.rooms.contains(id) {
    raise GroupConflict
  }
  guard self.rooms.length() < 64 else { fail("too many groups") }
  let source = match fields.get("source") {
    None => self.source
    Some(Object(spec)) if spec.length() == 2 =>
      match spec {
        { "kind": "test-tone", "uri": "tone://440", .. } => None
        { "kind": "file", "uri": "local", .. } if self.source
          is Some({ input: File(_), .. }) => self.source
        { "kind": "pcm", "uri": "app", .. } if self.source
          is Some({ input: App(_), .. }) => self.source
        _ => fail("unsupported source")
      }
    _ => fail("unsupported source")
  }
  let ids = validate_members(fields.get_or_default("members", []))
  let room = Room::new(id, id, self.origin, source)
  update_group(room, fields, now)
  self.rooms[id] = room
  self.replace_members(room, ids, self.origin + now)
  room
}
