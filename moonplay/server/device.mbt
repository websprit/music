///|
/// Keep the requested device mix separate from volatile telemetry.
#derive(ToJson, FromJson)
priv struct DeviceSettings {
  volume : Int32
  muted : Bool
  delay : Int32
  role : String
}

///|
fn DeviceSettings::check(self : DeviceSettings) -> Unit raise {
  guard self.volume >= 0 &&
    self.volume <= 100 &&
    self.delay >= 0 &&
    self.delay <= 5000000 &&
    @core.normalize_channel_role(self.role) == Some(self.role) else {
    fail("invalid device settings")
  }
}

///|
fn supported_commands(msg : @core.Message) -> Array[String]? raise {
  let fields = msg.payload.get_or_default(
    "player@v1_support",
    msg.payload.get_or_default("player_support", {}),
  )
  guard fields is { "supported_commands": commands, .. } else { return None }
  let names : Array[String] = @json.from_json(commands)
  guard names.length() <= 64 else { fail("too many commands") }
  Some(names)
}

///|
fn Player::supports(self : Player, cmd : @core.PlayerCommand) -> Bool {
  guard self.audio() else { return false }
  guard self.supported is Some(names) else { return true }
  names.contains(
    match cmd {
      Volume(_) => "volume"
      Mute(_) => "mute"
      AcousticDelay(_) => "set_acoustic_delay"
      ChannelRole(_) => "set_channel_role"
    },
  )
}

///|
fn settings_for(p : Player?) -> DeviceSettings {
  match p {
    Some(p) =>
      {
        volume: p.volume,
        muted: p.muted,
        delay: p.acoustic_delay_us,
        role: p.role,
      }
    None => { volume: 100, muted: false, delay: 0, role: "stereo", }
  }
}

///|
fn DeviceSettings::with_command(
  self : DeviceSettings,
  cmd : @core.PlayerCommand,
) -> DeviceSettings {
  match cmd {
    Volume(n) => { ..self, volume: n, }
    Mute(m) => { ..self, muted: m, }
    AcousticDelay(n) => { ..self, delay: n, }
    ChannelRole(role) => { ..self, role, }
  }
}

///|
fn Multiroom::restore_device(
  self : Multiroom,
  id : String,
  room : Room,
  p : Player,
  now : Int64,
) -> Unit {
  if self.settings.get(id) is Some(saved) {
    let cmds : Array[@core.PlayerCommand] = [
      Volume(room.group_volume.unwrap_or(saved.volume)),
      Mute(room.group_mute.unwrap_or(saved.muted)),
      AcousticDelay(saved.delay),
      ChannelRole(saved.role),
    ]
    for cmd in cmds {
      if p.supports(cmd) && !p.command(cmd, now) {
        p.stop()
        return
      }
    }
  } else {
    room.push_settings(p, now)
  }
}

///|
/// Validate the complete request before the store or the player can observe it.
fn Multiroom::prepare_device(
  self : Multiroom,
  next : Multiroom,
  id : String,
  cmd : @core.PlayerCommand,
  offline~ : Bool = false,
) -> ((Int64) -> Unit) raise {
  let p = self.player(id)
  if p is Some(player) && !player.closed {
    guard player.supports(cmd) else { raise UnsupportedCommand }
  } else if !offline {
    raise Offline
  }
  let prior = next.settings.get_or_default(id, settings_for(p))
  next.settings[id] = prior.with_command(cmd)
  sent => {
    if self.player(id) is Some(player) &&
      !player.closed &&
      player.supports(cmd) &&
      !player.command(cmd, sent) {
      player.stop()
    }
  }
}

///|
/// Lightweight identity for one connection. A calibration keeps only the
/// marker alive, never the socket, queued frames or player callbacks.
priv struct SessionMarker {
  mut changes : Int32
}

///|
priv struct Reported {
  volume : Int32?
  muted : Bool?
  delay : Int32?
  role : String?
}

///|
fn Reported::json(self : Reported) -> Json {
  let values : Map[String, Json] = Map([])
  if self.volume is Some(n) {
    values["volume"] = Json(n)
  }
  if self.muted is Some(v) {
    values["muted"] = Json(v)
  }
  if self.delay is Some(d) {
    values["acoustic_delay_us"] = Json(d)
  }
  if self.role is Some(r) {
    values["channel_role"] = Json(r)
  }
  Json::object(values)
}

///|
fn Player::pending_commands(self : Player) -> Json {
  let values : Array[String] = []
  if self.pending_volume is Some(_) {
    values.push("volume")
  }
  if self.pending_mute is Some(_) {
    values.push("mute")
  }
  if self.pending_delay is Some(_) {
    values.push("set_acoustic_delay")
  }
  if self.pending_role is Some(_) {
    values.push("set_channel_role")
  }
  Json(values)
}
