///|
#derive(ToJson, FromJson)
priv struct Stereo {
  left_speaker_id : String
  right_speaker_id : String
}

///|
fn Stereo::valid_for(self : Stereo, room : Room) -> Bool {
  self.left_speaker_id != self.right_speaker_id &&
  room.configured.contains(self.left_speaker_id) &&
  room.configured.contains(self.right_speaker_id)
}

///|
fn Stereo::members(self : Stereo) -> Array[String] {
  [self.left_speaker_id, self.right_speaker_id]
}

///|
/// Explicit pairing and manual channel changes both affect the displayed
/// layout. Don't show a working pair if one side is missing or duplicated.
fn Room::stereo_status(
  self : Room,
  ids : Array[String],
  settings : Map[String, DeviceSettings],
) -> Json {
  let left = []
  let right = []
  for key in ids {
    let role = if self.players.get(key) is Some(p) && !p.closed {
      p.role
    } else if settings.get(key) is Some(s) {
      s.role
    } else {
      "stereo"
    }
    match role {
      "left" => left.push(key)
      "right" => right.push(key)
      _ => ()
    }
  }
  if left.is_empty() && right.is_empty() {
    return Json::null()
  }
  let warnings = []
  if left.length() > 1 {
    warnings.push("duplicate_left")
  }
  if right.length() > 1 {
    warnings.push("duplicate_right")
  }
  if left.is_empty() {
    warnings.push("missing_left")
  }
  if right.is_empty() {
    warnings.push("missing_right")
  }
  if ids.length() > 2 && left.length() == 1 && right.length() == 1 {
    warnings.push("extra_members_in_stereo_pair")
  }
  {
    "mode": if warnings.is_empty() {
      "paired"
    } else {
      "misconfigured"
    },
    "left_speaker_id": if left.length() == 1 {
      Json(left[0])
    } else {
      Json::null()
    },
    "right_speaker_id": if right.length() == 1 {
      Json(right[0])
    } else {
      Json::null()
    },
    "warnings": Json(warnings),
  }
}

///|
/// Collect changes against the draft before queueing any command.
fn Multiroom::pair_devices(
  self : Multiroom,
  next : Multiroom,
  id : String,
  op : String,
  value : Json,
) -> ((Int64) -> Unit) raise {
  let live = self.lookup(id)
  let room = next.lookup(id)
  let roles : Map[String, String] = Map([])
  let members = live.configured.copy()
  for key, p in live.players {
    if p.audio() && !p.closed {
      members[key] = true
    }
  }
  let status = live.stereo_status(ordered_ids(members), self.settings)
  let pair : Stereo? = match op {
    "set" => Some(@json.from_json(value))
    "clear" => None
    "swap" => {
      guard status
        is { "left_speaker_id": String(l), "right_speaker_id": String(r), .. } else {
        fail("missing pair")
      }
      Some({ left_speaker_id: r, right_speaker_id: l, })
    }
    _ => fail("unknown stereo operation")
  }
  for key, _ in members {
    let p = live.players.get(key)
    let role = if p is Some(device) && !device.closed {
      device.role
    } else {
      self.settings.get_or_default(key, settings_for(p)).role
    }
    if role is ("left" | "right") {
      roles[key] = "stereo"
    }
  }
  if room.pair is Some(old) {
    for device in old.members() {
      roles[device] = "stereo"
    }
  }
  if pair is Some(p) {
    for device in p.members() {
      ignore(validated_id(device))
      guard room.configured.contains(device) || live.players.contains(device) else {
        fail("pair requires group members")
      }
      room.configured[device] = true
    }
    guard p.valid_for(room) else { fail("expected different speakers") }
    roles[p.left_speaker_id] = "left"
    roles[p.right_speaker_id] = "right"
  }
  room.pair = pair
  let updates = []
  for key, role in roles {
    updates.push(
      self.prepare_device(next, key, ChannelRole(role), offline=true),
    )
  }
  sent => {
    live.pair = pair
    if pair is Some(p) {
      for device in p.members() {
        live.configured[device] = true
      }
    }
    for update in updates {
      update(sent)
    }
  }
}

///|
/// A transfer can split a pair. Reset both channels in the same commit.
fn Multiroom::cleanup_pairs(
  self : Multiroom,
  next : Multiroom,
) -> (Int64) -> Unit {
  let reset : Array[(String, Room)] = []
  let detached : Array[Room] = []
  for id, room in next.rooms {
    if room.pair is Some(pair) && !pair.valid_for(room) {
      room.pair = None
      for device in pair.members() {
        if self.rooms.get(id) is Some(live) {
          let old = next.settings.get_or_default(
            device,
            settings_for(self.player(device)),
          )
          next.settings[device] = { ..old, role: "stereo", }
          reset.push((device, live))
        }
      }
    } else if room.pair is Some(pair) &&
      (
        !(next.settings.get(pair.left_speaker_id) is Some({ role: "left", .. })) ||
        !(next.settings.get(pair.right_speaker_id)
        is Some({ role: "right", .. }))
      ) {
      room.pair = None
      if self.rooms.get(id) is Some(live) {
        detached.push(live)
      }
    }
  }
  sent => {
    for room in detached {
      room.pair = None
    }
    for (key, room) in reset {
      room.pair = None
      if self.player(key) is Some(p) &&
        p.supports(ChannelRole("stereo")) &&
        !p.command(ChannelRole("stereo"), sent) {
        p.stop()
      }
    }
  }
}

///|
fn Multiroom::prepare_topology(
  self : Multiroom,
  next : Multiroom,
  action : Action,
  value : Json,
  now : Int64,
) -> ((Int64) -> Unit) raise {
  match action {
    Trust => {
      guard value is { "client_id": String(raw), .. } else {
        fail("invalid device")
      }
      let id = validated_id(raw)
      next.trusted[id] = TrustedDevice::parse(id, value)
      _ => {
        if !self.controller_allowed(id) &&
          self.player(id) is Some(p) &&
          p.roles.contains("controller@v1") {
          p.stop()
        }
      }
    }
    Revoke(id) => {
      guard next.trusted.contains(id) else { fail("unknown device") }
      next.trusted.remove(id)
      _ => {
        if self.player(id) is Some(p) &&
          (self.require_trusted_device || p.roles.contains("controller@v1")) {
          p.stop()
        }
      }
    }
    Pair(id, op) => self.pair_devices(next, id, op, value)
    SetRole(id) => {
      guard value is { "channel_role": String(raw), .. } &&
        @core.normalize_channel_role(raw) is Some(role) else {
        fail("invalid channel role")
      }
      self.prepare_device(
        next,
        validated_id(id),
        ChannelRole(role),
        offline=true,
      )
    }
    Batch(id) => {
      let room = self.lookup(id)
      let cmd = @core.PlayerCommand::decode(value)
      let operations = []
      for key, p in room.players {
        if p.audio() && !p.closed {
          operations.push(self.prepare_device(next, key, cmd))
        }
      }
      guard !operations.is_empty() else { raise Offline }
      sent => {
        for update in operations {
          update(sent)
        }
      }
    }
    Switch(key) => {
      let source = self.room_for(key)
      guard self.player(key) is Some(_) || source.configured.contains(key) else {
        raise Offline
      }
      let choices = ordered_ids(self.rooms)
      let mut i = 0
      while choices[i] != source.id {
        i += 1
      }
      let dest = if value is { "group_id": String(target), .. } {
        target
      } else {
        choices[(i + 1) % choices.length()]
      }
      let room = self.lookup(dest)
      next.move_player(key, next.lookup(dest), self.origin + now)
      sent => self.move_player(key, room, sent)
    }
    Topology => {
      guard value is { "topology": Object(spec), .. } else {
        fail("missing topology")
      }
      let assignments : Map[String, String] = Map([])
      let moves : Array[(String, Room)] = []
      for id, raw in spec {
        let dest = self.lookup(id)
        let ids = validate_members(raw)
        for key, _ in ids {
          guard !assignments.contains(key) else { fail("duplicate assignment") }
          assignments[key] = id
          moves.push((key, dest))
        }
      }
      for id, room in self.rooms {
        if id == "default" {
          continue
        }
        let existing = room.configured.copy()
        for key, _ in room.players {
          existing[key] = true
        }
        for key, _ in existing {
          if !assignments.contains(key) {
            moves.push((key, self.default_room))
          }
        }
      }
      for (key, dest) in moves {
        next.move_player(key, next.lookup(dest.id), self.origin + now)
      }
      sent => {
        for (key, dest) in moves {
          self.move_player(key, dest, sent)
        }
      }
    }
    _ => fail("unsupported operation")
  }
}
