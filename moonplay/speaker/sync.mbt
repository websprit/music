///|
/// Keep WS and UDP estimates independent. Switching transports must not turn
/// a difference in queueing delay into a sudden change in measured drift.
priv struct Sync {
  udp : Clock
  ws : Clock
  udp_gate : RttGate
  ws_gate : RttGate
  mut udp_samples : Int32
  mut ws_samples : Int32
  mut pending_t1 : Int64?
}

///|
fn Sync::new() -> Sync {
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
fn Sync::current(self : Sync, now : Int64) -> Clock? {
  if self.udp.count > 0 && now - self.udp.last <= 1500000L {
    Some(self.udp)
  } else if self.ws.count > 0 && now - self.ws.last <= 3000000L {
    Some(self.ws)
  } else {
    None
  }
}

///|
fn Sync::on_time(self : Sync, msg : @core.Message, t4 : Int64) -> Unit raise {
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
async fn Sync::probe(
  self : Sync,
  socket : @socket.UdpClient,
  hash : UInt32,
  seq : UInt32,
) -> Unit {
  let buf = FixedArray::make(512, b'\x00')
  let req : @core.SyncPacket = {
    flags: @core.HEARTBEAT,
    device_hash: hash,
    seq,
    t1_us: @transport.now_us(),
    t2_us: 0L,
    t3_us: 0L,
  }
  socket.send(req.encode())
  for ;; {
    let n = socket.recv(buf)
    let now = @transport.now_us()
    let reply = @core.SyncPacket::decode(Bytes::from_array(buf[:n])) catch {
      _ => continue
    }
    if !reply.is_response() ||
      reply.device_hash != hash ||
      reply.seq != seq ||
      reply.t1_us != req.t1_us {
      continue
    }
    if measure(req.t1_us, reply.t2_us, reply.t3_us, now) is Some(sample) &&
      self.udp_gate.accept(sample) is Some(best) &&
      self.udp.update(best) {
      self.udp_samples += 1
    }
    break
  }
}

///|
async fn Sync::udp_loop(
  self : Sync,
  address : @socket.Addr,
  hash : UInt32,
) -> Unit {
  let socket = @socket.UdpClient(address)
  defer socket.close()
  let mut seq = 0U
  for ;; {
    seq += 1U
    // ICMP errors and probe timeouts do not interrupt WS playback.
    ignore(@async.with_timeout_opt(150, () => self.probe(socket, hash, seq))) catch {
      err => if @async.is_being_cancelled() { raise err }
    }
    @async.sleep(if seq < 8U { 20 } else { 500 })
  }
}
