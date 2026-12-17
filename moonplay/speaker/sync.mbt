///|
using @clock {type Sync}

///|
priv enum ClockSocket {
  Connected(@socket.UdpClient)
  Bound(@socket.UdpServer, @socket.Addr)
}

///|
fn ClockSocket::close(self : ClockSocket) -> Unit {
  match self {
    Connected(socket) => socket.close()
    Bound(socket, _) => socket.close()
  }
}

///|
async fn probe_clock(
  sync : Sync,
  socket : ClockSocket,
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
  match socket {
    Connected(client) => client.send(req.encode())
    Bound(server, dest) => server.sendto(req.encode(), dest)
  }
  for ;; {
    let n = match socket {
      Connected(client) => client.recv(buf)
      Bound(server, dest) => {
        let (n, addr) = server.recvfrom(buf)
        if addr.to_string() != dest.to_string() {
          continue
        }
        n
      }
    }
    let now = @transport.now_us()
    let reply = @core.SyncPacket::decode(Bytes::from_array(buf[:n])) catch {
      _ => continue
    }
    if sync.on_udp(req, reply, now) {
      break
    }
  }
}

///|
async fn udp_loop(
  sync : Sync,
  address : @socket.Addr,
  hash : UInt32,
  local_ip : String?,
) -> Unit {
  // A reverse connection can target a secondary address. Send the clock
  // request from that same interface or it will fail the peer identity check.
  let socket : ClockSocket = if local_ip is Some(ip) {
    let bind = if ip.contains(":") && !ip.has_prefix("[") {
      "[" + ip + "]"
    } else {
      ip
    }
    let server = @socket.UdpServer(@socket.Addr::parse(bind + ":0"))
    ignore(@transport.prioritize_clock(server.fd(), address.is_ipv6()))
    Bound(server, address)
  } else {
    let client = @socket.UdpClient(address)
    ignore(@transport.prioritize_clock(client.fd(), address.is_ipv6()))
    Connected(client)
  }
  defer socket.close()
  let mut seq = 0U
  for ;; {
    seq += 1U
    // ICMP errors and probe timeouts do not interrupt WS playback.
    ignore(
      @async.with_timeout_opt(150, () => probe_clock(sync, socket, hash, seq)),
    ) catch {
      err => if @async.is_being_cancelled() { raise err }
    }
    @async.sleep(if seq < 8U { 20 } else { 500 })
  }
}
