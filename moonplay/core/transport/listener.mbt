///|
extern "C" fn mark_socket(fd : @types.Fd, v6 : Bool, audio : Bool) -> Bool = "moonplay_mark_socket"

///|
#cfg(platform="windows")
extern "C" fn accepted_peer(fd : @types.Fd) -> Bytes = "moonplay_accepted_peer"

///|
#cfg(platform="windows")
fn peer_address(tcp : @socket.Tcp, _addr : @socket.Addr) -> @socket.Addr raise {
  let peer = accepted_peer(tcp.fd())
  guard !peer.is_empty() else { fail("missing peer address") }
  @socket.Addr::parse(@utf8.decode(peer))
}

///|
#cfg(not(platform="windows"))
fn peer_address(_tcp : @socket.Tcp, addr : @socket.Addr) -> @socket.Addr {
  addr
}

///|
/// Best-effort traffic class for clock sync. A true return value indicates
/// local OS acceptance only, not effective prioritization on the network.
pub fn prioritize_clock(fd : @types.Fd, ipv6 : Bool) -> Bool {
  mark_socket(fd, ipv6, false)
}

///|
/// Preserve the actual peer from accept(). The HTTP connection's client_addr
/// can represent the local address for accepted TCP sockets in async 0.22.
pub(all) enum Listener {
  Http(@http.Server)
  Tcp(@socket.TcpServer)
}

///|
pub fn Listener::addr(self : Listener) -> @socket.Addr {
  match self {
    Http(s) => s.addr
    Tcp(s) => s.addr
  }
}

///|
pub struct Peer {
  addr : @socket.Addr
  http : @http.ServerConnection
  priv tcp : @socket.Tcp?
  priv mut upgraded : Bool
}

///|
pub async fn Peer::upgrade(
  self : Peer,
  request : @http.Request,
) -> @websocket.Conn {
  let ws = @async.with_timeout(5000, () => {
    @websocket.from_http_server(request, self.http)
  })
  self.upgraded = true
  ws
}

///|
pub fn Peer::prioritize_audio(self : Peer) -> Bool? {
  guard self.tcp is Some(tcp) else { return None }
  tcp.enable_keepalive(
    idle_before_keep_alive=10,
    keep_alive_interval=10,
    keep_alive_count=3,
  ) catch {
    _ => ()
  }
  Some(mark_socket(tcp.fd(), self.addr.is_ipv6(), true))
}

///|
async fn Peer::serve(
  self : Peer,
  handle : async (@http.Request, Peer) -> Unit,
) -> Unit {
  defer self.http.close()
  for ;; {
    let request = @async.with_timeout(15000, () => self.http.read_request())
    handle(request, self)
    if self.upgraded {
      return
    }
    self.http.end_response()
    if request.headers.get("connection") is Some(v) && v.to_lower() == "close" {
      return
    }
  }
}

///|
pub async fn Listener::listen(
  self : Listener,
  limit : Int32,
  handle : async (@http.Request, Peer) -> Unit,
) -> Unit {
  match self {
    Tcp(server) =>
      server.run_forever(max_connections=limit, allow_failure=true, (tcp, addr) => {
        let peer : Peer = {
          addr: peer_address(tcp, addr),
          http: @http.ServerConnection::new(tcp),
          tcp: Some(tcp),
          upgraded: false,
        }
        peer.serve(handle)
      })
    Http(server) => {
      defer server.close()
      let slots = @async.Semaphore(limit)
      @async.with_task_group() <| group => {
        for ;; {
          slots.acquire()
          let (http, addr) = server.accept()
          group.spawn_bg(allow_failure=true, () => {
            defer slots.release()
            let peer : Peer = { addr, http, tcp: None, upgraded: false, }
            peer.serve(handle)
          })
        }
      }
    }
  }
}
