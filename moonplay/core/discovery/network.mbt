///|
fn group_addr() -> @socket.Addr {
  @socket.Addr::new(0xe00000fbU, 5353)
}

///|
/// Answer only questions sent to the multicast group. Use a separate
/// send socket on the selected interface, never a wildcard responder.
pub async fn respond(
  addr : @socket.Addr,
  name : String,
  bearer~ : Bool,
  server_id~ : String = "moonplay-local",
  on_ready~ : () -> Unit raise = () => (),
) -> Unit {
  let service = Service::new(name, addr, bearer, server_id~)
  let group = group_addr()
  let listener = @socket.UdpServer::multicast(group, interface_addr=addr)
  defer listener.close()
  let socket = @socket.UdpServer(
    @socket.Addr::new(addr.ip(), 5353),
    reuse_port_lb=true,
  )
  defer socket.close()
  socket.set_multicast_interface(addr)
  socket.set_multicast_ttl(255)
  socket.set_multicast_loopback(true)
  let buf = FixedArray::make(MAX_PACKET + 1, b'\x00')
  let loopback = addr.ip() >> 24 == 127U
  on_ready()
  let mut next_multicast = 0L
  let mut published = false
  defer (if published {
    @async.protect_from_cancel(() => {
      socket.sendto(service.response(goodbye=true), group)
    }) catch {
      _ => ()
    }
  })
  let mut start = @async.now()
  let mut sent = 0
  for ;; {
    let (n, peer) = listener.recvfrom(buf)
    let now = @async.now()
    if now - start >= 1000L {
      start = now
      sent = 0
    }
    guard n > 0 &&
      n <= MAX_PACKET &&
      sent < 32 &&
      !peer.is_ipv6() &&
      usable(peer.ip()) &&
      (peer.ip() >> 24 == 127U) == loopback else {
      continue
    }
    let reply = service.reply(Bytes::from_array(buf[:n]), peer.port()) catch {
      _ => None
    }
    guard reply is Some((data, unicast)) else { continue }
    if !unicast {
      if now < next_multicast {
        continue
      }
      next_multicast = now + 1000L
    }
    sent += 1
    socket.sendto(data, if unicast { peer } else { group }) catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        continue
      }
    }
    if !unicast {
      published = true
    }
  }
}

///|
/// Short, one-shot IPv4 browsing on a single caller-selected interface.
/// The socket is never connected to a discovered host.
pub async fn browse(
  interface_ip : String,
  timeout_ms~ : Int32 = 1500,
) -> Array[Endpoint] {
  let addr = @socket.Addr::parse("\{interface_ip}:0")
  guard timeout_ms >= 100 &&
    timeout_ms <= 10000 &&
    !addr.is_ipv6() &&
    usable(addr.ip()) else {
    fail("expected a local IPv4 address and 100..10000 ms timeout")
  }
  let socket = @socket.UdpServer(addr)
  defer socket.close()
  socket.set_multicast_interface(addr)
  socket.set_multicast_ttl(255)
  socket.set_multicast_loopback(true)
  let found : Map[(String, Int32), Endpoint] = Map([])
  let loopback = addr.ip() >> 24 == 127U
  let buf = FixedArray::make(MAX_PACKET + 1, b'\x00')
  let request = query()
  let start = @async.now()
  let mut resent = false
  let group = group_addr()
  socket.sendto(request, group)
  for _ in 0..<256 {
    let elapsed = (@async.now() - start).to_int()
    if elapsed >= timeout_ms {
      break
    }
    if elapsed >= 450 && !resent {
      socket.sendto(request, group)
      resent = true
    }
    let until = if resent { timeout_ms } else { timeout_ms.min(450) }
    let packet = @async.with_timeout_opt(until - elapsed, () => {
      socket.recvfrom(buf)
    })
    guard packet is Some((n, peer)) &&
      n <= MAX_PACKET &&
      !peer.is_ipv6() &&
      (peer.ip() >> 24 == 127U) == loopback else {
      continue
    }
    let endpoints = parse_reply(Bytes::from_array(buf[:n]), peer) catch {
      _ => []
    }
    for endpoint in endpoints {
      if found.length() < 64 {
        found[(endpoint.host, endpoint.port)] = endpoint
      }
    }
  }
  let results = found.values().to_array()
  results.sort_by((a, b) => {
    if a.host == b.host {
      a.port - b.port
    } else {
      a.host.compare(b.host)
    }
  })
  results
}
