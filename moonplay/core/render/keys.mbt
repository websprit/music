///|
/// Actions polled from the host on the speaker's event loop. A local volume
/// key changes only this output. Media sends a group command when trusted.
pub(all) enum DeviceAction {
  Media(Json)
  Local(@core.PlayerCommand)
  Focus(String, Double)
  Stop
}

///|
/// Native key numbers shared by embedded and host receivers.
pub fn key(code : Int32, n : Int32) -> DeviceAction? {
  let action : DeviceAction = match code {
    1 => Stop
    2 => Media({ "command": "play" })
    3 => Media({ "command": "pause" })
    4 => Media({ "command": "stop" })
    5 => Media({ "command": "next" })
    6 => Media({ "command": "previous" })
    7 => Media({ "command": "seek", "position_ms": Json(n) })
    8 => Media({ "command": "seek_relative", "offset_ms": Json(n) })
    9 => Media({ "command": "volume", "volume": Json(n) })
    10 => Media({ "command": "volume_relative", "volume_relative": Json(n) })
    11 => Media({ "command": "mute", "mute": Json(n != 0) })
    12 => Local(Volume(n.clamp(min=0, max=100)))
    13 => Local(Mute(n != 0))
    14 => Focus("full", 0.0)
    15 => Focus("duck", n.to_double())
    16 => Focus("lost", 0.0)
    17 => Local(AcousticDelay(n.clamp(min=0, max=5000000)))
    _ => return None
  }
  Some(action)
}

///|
pub fn focus_gain(mode : String, db : Double) -> Double raise {
  match mode {
    "lost" => 0.0
    "full" => 1.0
    "duck" =>
      @math.pow(10.0, (if db < 0.0 { db.max(-96.0) } else { -15.0 }) / 20.0)
    _ => fail("unsupported audio focus")
  }
}
