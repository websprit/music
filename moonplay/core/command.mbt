///|
/// Speaker commands with a single parameter. Encoding preserves false and 0.
#derive(Eq)
pub(all) enum PlayerCommand {
  Volume(Int32)
  Mute(Bool)
  AcousticDelay(Int32)
  ChannelRole(String)
}

///|
pub fn PlayerCommand::decode(value : Json) -> PlayerCommand raise {
  guard value is Object(fields) && fields.length() == 2 else {
    raise InvalidMessage("expected command and one parameter")
  }
  match value {
    { "command": "volume", "volume": v, .. } => {
      let volume : Int32 = @json.from_json(v)
      guard volume >= 0 && volume <= 100 else { raise InvalidMessage("volume") }
      Volume(volume)
    }
    { "command": "set_acoustic_delay", "acoustic_delay_us": v, .. } => {
      let us : Int32 = @json.from_json(v)
      guard us >= 0 && us <= 5000000 else {
        raise InvalidMessage("acoustic_delay_us")
      }
      AcousticDelay(us)
    }
    { "command": "mute", "mute": True, .. } => Mute(true)
    { "command": "mute", "mute": False, .. } => Mute(false)
    { "command": "set_channel_role", "channel_role": String(raw), .. } => {
      guard normalize_channel_role(raw) is Some(role) else {
        raise InvalidMessage("channel_role")
      }
      ChannelRole(role)
    }
    _ => raise InvalidMessage("unsupported player command")
  }
}

///|
pub fn PlayerCommand::encode(self : PlayerCommand) -> Json {
  match self {
    Volume(n) => { "command": "volume", "volume": Json(n) }
    AcousticDelay(us) =>
      { "command": "set_acoustic_delay", "acoustic_delay_us": Json(us) }
    Mute(m) => { "command": "mute", "mute": Json(m) }
    ChannelRole(role) =>
      { "command": "set_channel_role", "channel_role": Json(role) }
  }
}
