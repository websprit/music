///|
/// Match BTreeSet<String> ordering by UTF-8 bytes. MoonBit's default String
/// comparison compares lengths first.
fn[T] ordered_ids(items : Map[String, T]) -> Array[String] {
  let keyed = items.keys().map(id => (id, @utf8.encode(id))).to_array()
  keyed.sort_by((a, b) => a.1.lexical_compare(b.1))
  keyed.map(item => item.0)
}

///|
/// Ignore old client/state echoes during command delivery, but accept local
/// adjustments again after a bounded acknowledgement interval.
fn[T : Eq] acknowledged(pending : (T, Int64)?, value : T, now : Int64) -> Bool {
  guard pending is Some((expected, deadline)) else { return true }
  value == expected || now >= deadline
}

///|
fn Player::command(
  self : Player,
  command : @core.PlayerCommand,
  now : Int64,
) -> Bool {
  let message : @core.Message = {
    kind: "server/command",
    payload: { "player": command.encode() },
  }
  if self.closed ||
    !(self.out.try_put(Text(message.encode())) catch { _ => false }) {
    return false
  }
  match command {
    Volume(n) => {
      self.volume = n
      self.pending_volume = Some((n, now + 2000000L))
    }
    Mute(muted) => {
      self.muted = muted
      self.pending_mute = Some((muted, now + 2000000L))
    }
    ChannelRole(role) => {
      self.role = role
      self.pending_role = Some((role, now + 2000000L))
    }
    AcousticDelay(us) => {
      self.acoustic_delay_us = us
      self.pending_delay = Some((us, now + 2000000L))
    }
  }
  true
}

///|
fn Room::push_settings(self : Room, player : Player, now : Int64) -> Unit {
  if self.group_mute is Some(muted) &&
    player.supports(Mute(muted)) &&
    !player.command(Mute(muted), now) {
    player.stop()
  }
  if self.group_volume is Some(v) &&
    player.supports(Volume(v)) &&
    !player.command(Volume(v), now) {
    player.stop()
  }
}

///|
fn Room::levels(self : Room) -> (Int32, Bool) {
  let mut sum = 0
  let mut n = 0
  let mut muted = true
  for _, p in self.players {
    if !p.closed && p.audio() {
      n += 1
      sum += p.volume
      muted = muted && p.muted
    }
  }
  if n == 0 {
    (self.group_volume.unwrap_or(100), self.group_mute.unwrap_or(false))
  } else {
    ((sum + n / 2) / n, muted)
  }
}

///|
/// Preserve each volume's distance from the group average. Redistribute any
/// clipping remainder in deterministic ID order so the average stays exact.
fn group_levels(
  levels : Array[Int32],
  target : Int32,
  preserve : Bool,
) -> Array[Int32] {
  let n = levels.length()
  if n == 0 || !preserve {
    return Array::make(n, target)
  }
  let average = (levels.fold(init=0, (a, b) => a + b) + n / 2) / n
  let out = levels.map(v => (v + target - average).clamp(min=0, max=100))
  let mut remaining = target * n - out.fold(init=0, (a, b) => a + b)
  for i, v in out {
    if remaining == 0 {
      break
    }
    let delta = remaining.clamp(min=-v, max=100 - v)
    out[i] += delta
    remaining -= delta
  }
  out
}

///|
fn Room::set_volume(self : Room, target : Int32, now : Int64) -> Unit {
  let active = ordered_ids(self.players)
    .map(id => self.players.get(id).unwrap())
    .filter(p => !p.closed && p.supports(Volume(target)))
  let volumes = group_levels(
    active.map(p => p.volume),
    target,
    self.preserve_offsets,
  )
  self.group_volume = Some(target)
  for i, p in active {
    if !p.command(Volume(volumes[i]), now) {
      p.stop()
    }
  }
}

///|
/// Resolve relative operations against one snapshot, before a save may yield
/// to incoming player state reports.
priv enum GroupControl {
  Volume(Int32)
  Mute(Bool)
  Playback(TransportCommand)
}

///|
fn Room::resolve(self : Room, value : Json) -> GroupControl raise {
  guard value is Object(fields) else { fail("expected group control object") }
  match value {
    { "command": "volume", "volume": n, .. } if fields.length() == 2 => {
      let volume : Int32 = @json.from_json(n)
      guard volume >= 0 && volume <= 100 else { fail("invalid volume") }
      Volume(volume)
    }
    { "command": "volume_relative", "volume_relative": n, .. } if fields.length() ==
      2 => {
      let step : Int32 = @json.from_json(n)
      Volume(
        (self.levels().0 + step.clamp(min=-100, max=100)).clamp(min=0, max=100),
      )
    }
    { "command": String(cmd), .. } if fields.length() == 1 &&
      cmd is ("mute" | "unmute" | "toggle_mute") =>
      Mute(if cmd == "toggle_mute" { !self.levels().1 } else { cmd == "mute" })
    _ => Playback(TransportCommand::decode(value))
  }
}

///|
fn Room::set_mute(self : Room, mute : Bool, sent : Int64) -> Unit {
  self.group_mute = Some(mute)
  for _, p in self.players {
    if !p.closed && p.supports(Mute(mute)) && !p.command(Mute(mute), sent) {
      p.stop()
    }
  }
}
