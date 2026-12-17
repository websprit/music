///|
/// One authenticated sender owns the device at a time. Keep accepting after
/// rejected handshakes without disturbing the current output or retry budget.
async fn passive(
  ip : String,
  port : Int32,
  path : String,
  auth : String?,
  id : String,
  name : String?,
  ready : (@socket.Addr) -> Unit,
  exchange : async (@websocket.Conn, String) -> Report,
) -> Report {
  let host = if ip.contains(":") && !ip.has_prefix("[") {
    "[" + ip + "]"
  } else {
    ip
  }
  let addr = @socket.Addr::parse("\{host}:\{port}")
  let loopback = if addr.is_ipv6() {
    addr.to_string().has_prefix("[::1]:")
  } else {
    addr.ip() >> 24 == 127U
  }
  guard loopback || auth is Some(_) else {
    fail("a device token is required on a non-loopback listener")
  }
  let http = @socket.TcpServer(addr, reuse_addr=true)
  defer http.close()
  let mut active = false
  let result : Result[Report, Error] = @async.with_task_group() <| group => {
    if name is Some(label) {
      group.spawn_bg(() => {
        @discovery.respond(
          http.addr,
          label,
          speaker=true,
          bearer=auth is Some(_),
          server_id=id,
          on_ready=() => ready(http.addr),
        )
      })
    } else {
      ready(http.addr)
    }
    let listener : @transport.Listener = Tcp(http)
    listener.listen(8) <| ((req, client) => {
      let conn = client.http
      if req.meth != Get || req.path != path {
        return conn.send_response(404, "Not Found")
      }
      if req.headers.contains("origin") {
        return conn.send_response(403, "Forbidden")
      }
      if !@transport.matches_header(auth, req.headers.get("authorization")) {
        return conn.send_response(401, "Unauthorized")
      }
      if active {
        return conn.send_response(409, "Conflict")
      }
      active = true
      defer {
        active = false
      }
      let peer = client.addr.to_string().rev_split_once(":").unwrap().0.to_owned()
      ignore(client.prioritize_audio())
      let ws = client.upgrade(req)
      defer ws.close()
      let report = Ok(exchange(ws, peer)) catch { e => Err(e) }
      group.return_immediately(report)
    })
    fail("speaker listener closed")
  }
  match result {
    Ok(report) => report
    Err(e) => raise e
  }
}
