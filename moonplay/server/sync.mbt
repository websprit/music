///|
/// Only an active session which has opted into UDP can time out. Do not carry
/// the timestamp over to a new connection with the same client_id.
fn Room::accept_probe(
  self : Room,
  data : BytesView,
  now : Int64,
  peer? : @socket.Addr,
) -> @core.SyncPacket? {
  let packet = @core.SyncPacket::decode(data) catch { _ => return None }
  if packet.is_response() {
    return None
  }
  let mut known = false
  for _, player in self.players {
    if player.closed || player.hash != packet.device_hash {
      continue
    }
    if peer is Some(src) && player.peer is Some(ws) {
      if src.is_ipv6() || ws.is_ipv6() {
        if src.to_string().split("]").next() != ws.to_string().split("]").next() {
          continue
        }
      } else if src.ip() != ws.ip() {
        continue
      }
    }
    known = true
    player.last_udp = Some(now)
  }
  if !known {
    return None
  }
  Some({ ..packet, flags: packet.flags | @core.RESPONSE, t2_us: now, })
}

///|
fn Room::expire(self : Room, now : Int64) -> Unit {
  for _, player in self.players {
    if !player.closed && player.last_udp is Some(last) && now - last > 3000000L {
      player.stop()
    }
  }
}

///|
async fn Multiroom::reflect(
  self : Multiroom,
  socket : @socket.UdpServer,
) -> Unit {
  let buf = FixedArray::make(512, b'\x00')
  for ;; {
    let (len, addr) = socket.recvfrom(buf)
    let received = @transport.now_us() - self.origin
    let bytes = Bytes::from_array(buf[:len])
    let mut result = None
    for _, room in self.rooms {
      if room.accept_probe(bytes, received, peer=addr) is Some(packet) {
        result = Some(packet)
        break
      }
    }
    guard result is Some(packet) else { continue }
    let reply : @core.SyncPacket = {
      ..packet,
      t3_us: @transport.now_us() - self.origin,
    }
    socket.sendto(reply.encode(), addr) catch {
      err => if @async.is_being_cancelled() { raise err }
    }
  }
}
