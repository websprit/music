///|
/// Keep WS and UDP estimates independent. Switching transports must not turn
/// a difference in queueing delay into a sudden change in measured drift.
pub struct Sync {
  udp : Clock
  ws : Clock
  udp_gate : RttGate
  ws_gate : RttGate
  mut udp_samples : Int32
  mut ws_samples : Int32
  mut pending_t1 : Int64?
}

///|
pub fn Sync::new() -> Sync {
  {
    udp: Clock::new(),
    ws: Clock::new(),
    udp_gate: RttGate::new(),
    ws_gate: RttGate::new(),
    udp_samples: 0,
    ws_samples: 0,
    pending_t1: None,
  }
}

///|
pub fn Sync::current(self : Sync, now : Int64) -> Clock? {
  if self.udp.count > 0 && now - self.udp.last <= 1500000L {
    Some(self.udp)
  } else if self.ws.count > 0 && now - self.ws.last <= 3000000L {
    Some(self.ws)
  } else {
    None
  }
}

///|
pub fn Sync::on_time(
  self : Sync,
  msg : @core.Message,
  t4 : Int64,
) -> Unit raise {
  let t1 = msg.time("client_transmitted")
  if self.pending_t1 != Some(t1) {
    return
  }
  self.pending_t1 = None
  if measure(
      t1,
      msg.time("server_received"),
      msg.time("server_transmitted"),
      t4,
    )
    is Some(sample) &&
    self.ws_gate.accept(sample) is Some(best) &&
    self.ws.update(best) {
    self.ws_samples += 1
  }
}

///|
pub fn Sync::begin_ws(self : Sync, now : Int64) -> @core.Message {
  self.pending_t1 = Some(now)
  {
    kind: "client/time",
    payload: { "client_transmitted": @core.time_number(now) },
  }
}

///|
pub fn Sync::on_udp(
  self : Sync,
  req : @core.SyncPacket,
  reply : @core.SyncPacket,
  now : Int64,
) -> Bool {
  if !reply.is_response() ||
    reply.device_hash != req.device_hash ||
    reply.seq != req.seq ||
    reply.t1_us != req.t1_us {
    return false
  }
  if measure(req.t1_us, reply.t2_us, reply.t3_us, now) is Some(sample) &&
    self.udp_gate.accept(sample) is Some(best) &&
    self.udp.update(best) {
    self.udp_samples += 1
  }
  true
}
