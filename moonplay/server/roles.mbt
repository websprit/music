///|
#derive(ToJson)
priv struct TrustedDevice {
  name : String
  trust_level : String
}

///|
fn TrustedDevice::parse(id : String, value : Json) -> TrustedDevice raise {
  guard value is Object(fields) else { fail("invalid device") }
  let raw : String = @json.from_json(fields.get_or_default("name", Json(id)))
  let name = if raw.trim().is_empty() { id } else { raw.trim().to_owned() }
  guard @utf8.encode(name).length() <= 256 &&
    !name.iter().any(c => c.is_control()) else {
    fail("invalid device name")
  }
  let level : String = @json.from_json(
    fields.get_or_default("trust_level", "native"),
  )
  let trust_level = match level.trim().to_owned().to_lower() {
    "" | "native" => "native"
    "player" | "player-only" | "player_only" => "player-only"
    "readonly" | "read-only" | "read_only" => "readonly"
    _ => fail("unsupported trust level")
  }
  { name, trust_level, }
}

///|
fn Multiroom::controller_allowed(self : Multiroom, id : String) -> Bool {
  self.trusted.get(id) is Some({ trust_level: "native", .. })
}

///|
fn Player::audio(self : Player) -> Bool {
  self.roles.contains("player@v1")
}

///|
fn Multiroom::roles(
  self : Multiroom,
  id : String,
  msg : @core.Message,
) -> Array[String] {
  let roles = []
  guard msg.payload is { "supported_roles": Array(requested), .. } else {
    return roles
  }
  for
    name in [
      "player@v1", "controller@v1", "metadata@v1", "artwork@v1", "color@v1", "visualizer@v1",
    ] {
    if requested.contains(Json(name)) &&
      (name != "controller@v1" || self.controller_allowed(id)) {
      roles.push(name)
    }
  }
  roles
}

///|
async fn Multiroom::media_key(
  self : Multiroom,
  id : String,
  player : Player,
  command : Json,
  group : @async.TaskGroup[Unit],
) -> Unit {
  guard player.roles.contains("controller@v1") && self.controller_allowed(id) else {
    player.send_control({
      kind: "server/error",
      payload: { "code": "forbidden", "message": "controller role required" },
    })
    return
  }
  let cmd : Json = match command {
    { "command": "seek_relative", "offset_ms": ms, .. } =>
      { "command": "seek_relative", "position_ms": ms }
    { "command": "mute", "mute": False, .. } => { "command": "unmute" }
    { "command": "mute", "mute": True, .. } => { "command": "mute" }
    _ => command
  }
  let room = self.room_for(id)
  ignore(self.change(Transport(room.id), cmd, None, group)) catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      player.send_control({
        kind: "server/error",
        payload: { "code": "invalid_command", "message": "invalid media key" },
      })
    }
  }
  room.notify_roles(player, @transport.now_us() - self.origin)
}

///|
fn Room::notify_roles(self : Room, p : Player, now : Int64) -> Unit {
  let fields : Map[String, Json] = Map([])
  let t = self.timeline
  let (position, duration) = self.progress(now)
  let mode = if self.playlist is Some(list) { list.repeat } else { "off" }
  let shuffle = self.playlist is Some(list) && list.shuffle
  if p.roles.contains("metadata@v1") {
    let metadata : Map[String, Json] = if self.track.metadata is Object(data) {
      data.copy()
    } else {
      Map([])
    }
    metadata["timestamp"] = @core.time_number(now)
    metadata["repeat"] = Json(mode)
    metadata["shuffle"] = Json(shuffle)
    metadata["progress"] = {
      "track_progress": @core.time_number(position),
      "track_duration": @core.time_number(duration),
      "playback_speed": if t.state == Playing {
        1000
      } else {
        0
      },
    }
    fields["metadata"] = Json::object(metadata)
  }
  if p.roles.contains("controller@v1") {
    let (volume, muted) = self.levels()
    fields["controller"] = {
      "supported_commands": [
        "play", "pause", "stop", "volume", "volume_relative", "mute", "seek", "seek_relative",
        "next", "previous",
      ],
      "volume": Json(volume),
      "muted": Json(muted),
      "position_ms": @core.time_number(position),
      "seek_max_ms": @core.time_number(duration),
      "repeat": Json(mode),
      "shuffle": Json(shuffle),
    }
  }
  if p.roles.contains("color@v1") {
    let color : Map[String, Json] = if self.track.metadata
      is { "color": Object(data), .. } {
      data.copy()
    } else {
      {
        "primary": [48, 140, 220],
        "accent": [252, 174, 85],
        "background_dark": [15, 22, 31],
        "background_light": [240, 244, 250],
        "on_dark": [255, 255, 255],
        "on_light": [0, 0, 0],
      }
    }
    color["timestamp"] = @core.time_number(now)
    fields["color"] = Json::object(color)
  }
  if !fields.is_empty() {
    p.send_control({ kind: "server/state", payload: fields, })
  }
}

///|
fn Player::start_visualizer(self : Player) -> Unit {
  if self.roles.contains("visualizer@v1") {
    self.send_control({
      kind: "stream/start",
      payload: {
        "visualizer": { "types": ["loudness", "peak"], "rate_max": 25 },
      },
    })
  }
}

///|
fn Room::visualize(self : Room, pts : Int64, samples : Array[Int32]) -> Unit {
  guard self.frame_index % 2 == 0 &&
    self.players.values().any(p => p.roles.contains("visualizer@v1")) else {
    return
  }
  let mut peak = 0
  let mut energy = 0.0
  for sample in samples {
    peak = peak.max(sample.abs())
    energy += sample.to_double() * sample.to_double()
  }
  let rms = (energy / samples.length().to_double()).sqrt()
  let level = (rms / 8388608.0 * 65535.0).clamp(min=0.0, max=65535.0).to_int()
  let loudness : @core.Frame = {
    kind: 16,
    timestamp_us: pts,
    payload: Bytes::from_array([(level >> 8).to_byte(), level.to_byte()])[:],
  }
  let strength : @core.Frame = {
    kind: 20,
    timestamp_us: pts,
    payload: Bytes::from_array([(peak >> 15).min(255).to_byte()])[:],
  }
  for _, p in self.players {
    if p.roles.contains("visualizer@v1") && !p.closed {
      for frame in [loudness, strength] {
        ignore(
          p.out.try_put(Audio(frame.encode(), pts, p.generation)) catch {
            _ => false
          },
        )
      }
    }
  }
}

///|
fn Multiroom::security(self : Multiroom, access : Access) -> Json {
  let items : Array[Json] = []
  for id, device in self.trusted {
    items.push({
      "client_id": Json(id),
      "name": Json(device.name),
      "trust_level": Json(device.trust_level),
    })
  }
  {
    "control_token_required": Json(access.control is Some(_)),
    "device_token_required": Json(access.device is Some(_)),
    "require_trusted_device": Json(self.require_trusted_device),
    "trusted_devices": Json::array(items),
  }
}

///|
fn Multiroom::diagnostics(self : Multiroom) -> Json {
  let devices : Map[String, Json] = Map([])
  for _, r in self.rooms {
    for id, p in r.players {
      devices[id] = {
        "audio_dscp_set": Json(p.audio_marked),
        "waiting_packets": Json(p.waiting.length()),
        "buffered_bytes": Json(p.tracker.bytes),
        "dropped": Json(p.total_drops),
        "consecutive_drops": Json(p.drops),
        "receiver_disruptions": Json(p.disruptions),
        "udp": Json(p.last_udp is Some(_)),
        "roles": Json(p.roles),
        "extra_lead_us": @core.time_number(p.buffer_extra),
        "max_write_us": @core.time_number(p.worst_write),
        "opus_bitrate": Json(r.bitrate),
      }
    }
  }
  {
    "revision": @core.time_number(self.revision),
    "speakers": Json::object(devices),
    "group_count": Json(self.rooms.length()),
    "clock_dscp_set": Json(self.clock_marked),
    "pending_handshakes": Json(self.handshakes),
  }
}
