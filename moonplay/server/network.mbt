///|
fn Player::drop_packet(self : Player) -> Unit {
  self.drops += 1
  self.total_drops += 1
  self.pressure = true
}

///|
fn Player::observe_write(self : Player, elapsed : Int64) -> Unit {
  self.worst_write = self.worst_write.max(elapsed)
  if elapsed > 20000L {
    self.slow_writes += 1
  }
}

///|
/// Sample once per second. A blocked PCM peer must not lower the Opus
/// bitrate for unrelated rooms. Latency growth is capped at 400 ms.
fn Room::tune(self : Room) -> Unit {
  let mut congested = false
  let mut active = false
  for _, p in self.players {
    if !p.closed && p.available && p.audio() {
      let pressure = p.slow_writes >= 3 ||
        p.worst_write >= 100000L ||
        p.drops > 0 ||
        p.pressure
      if pressure {
        p.buffer_extra = (p.buffer_extra + 100000L).min(400000L)
      } else {
        p.buffer_extra = (p.buffer_extra - 10000L).max(0L)
      }
      if p.format.codec == "opus" {
        active = true
        congested = congested || pressure
      }
    }
    p.slow_writes = 0
    p.pressure = false
    p.worst_write = 0L
  }
  if !active {
    self.stable_seconds = 0
    return
  }
  self.stable_seconds = if congested { 0 } else { self.stable_seconds + 1 }
  let target = if congested {
    match self.bitrate {
      256000 => 192000
      192000 => 128000
      128000 => 96000
      _ => 64000
    }
  } else if self.stable_seconds >= 10 {
    self.stable_seconds = 0
    match self.bitrate {
      64000 => 96000
      96000 => 128000
      128000 => 192000
      _ => 256000
    }
  } else {
    self.bitrate
  }
  if self.bitrate != target &&
    self.encoder is Some(enc) &&
    enc.set_bitrate(target) {
    self.bitrate = target
  }
}
