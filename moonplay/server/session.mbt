///|
async fn reject(ws : @websocket.Conn, code : String, message : String) -> Unit {
  let err : @core.Message = {
    kind: "server/error",
    payload: { "code": Json(code), "message": Json(message) },
  }
  @async.with_timeout(4000, () => {
    ws.send_text(err.encode())
    ws.send_close(code=PolicyViolation)
  })
}

///|
/// Serialize control and media writes. Measure T3 here so any time spent in
/// the queue is excluded from the round trip measured by the speaker.
async fn Player::write_loop(
  self : Player,
  ws : @websocket.Conn,
  origin : Int64,
) -> Unit {
  for ;; {
    let item = self.out.get()
    @async.with_timeout(4000, () => {
      match item {
        Text(text) => ws.send_text(text)
        Time(t1, t2) => {
          let response : @core.Message = {
            kind: "server/time",
            payload: {
              "client_transmitted": @core.time_number(t1),
              "server_received": @core.time_number(t2),
              "server_transmitted": @core.time_number(
                @transport.now_us() - origin,
              ),
            },
          }
          ws.send_text(response.encode())
        }
        Audio(wire, pts, generation) =>
          if generation == self.generation &&
            pts + 20000L > @transport.now_us() - origin + self.advance_us() {
            ws.send_binary(wire)
          }
      }
    })
  }
}

///|
async fn Multiroom::session(
  self : Multiroom,
  ws : @websocket.Conn,
  peer : @socket.Addr,
  hello_message : @core.Message,
) -> Unit {
  let first = @async.with_timeout(10000, () => @transport.receive(ws))
  guard first is Control(message) else {
    return reject(ws, "invalid_hello", "expected client/hello")
  }
  guard message.payload is { "client_id": String(id), .. } else {
    return reject(ws, "invalid_hello", "missing client id")
  }
  let room = self.room_for(id)
  let hello = parse_hello(message, room.rate, room.encoder is Some(_)) catch {
    _ =>
      return reject(
        ws, "invalid_hello", "expected player@v1 with compatible audio formats",
      )
  }
  if self.player(hello.id) is Some(_) {
    return reject(ws, "duplicate_client_id", "client_id is already connected")
  }
  let player = Player::new(hello, peer~)
  // Give a new player time to advertise its output latency before fixing
  // the first presentation timestamp. Legacy peers may omit client/state.
  player.ready_at = @transport.now_us() - self.origin + 100000L
  room.players[hello.id] = player
  defer self.disconnect(hello.id)
  defer player.stop()
  player.out.put(Text(hello_message.encode()))
  player.out.put(Text(room.group_message().encode()))
  room.push_settings(player, @transport.now_us())
  if room.timeline.state == Playing {
    player.out.put(Text(start_message(player.format, player.role).encode()))
  }
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true, () => player.write_loop(ws, self.origin))
    for ;; {
      guard @transport.receive(ws) is Control(msg) else { continue }
      match msg.kind {
        "client/time" =>
          player.out.put(
            Time(
              msg.time("client_transmitted"),
              @transport.now_us() - self.origin,
            ),
          )
        "client/state" => player.update_state(msg, now=@transport.now_us())
        "client/goodbye" => break
        _ => ()
      }
    }
  }
}

///|
fn Player::new(hello : Hello, peer? : @socket.Addr) -> Player {
  {
    peer,
    name: hello.name,
    advertised_capacity: hello.capacity,
    format: hello.format,
    hash: @core.device_hash(hello.id),
    last_udp: None,
    tracker: BufferTracker::new(hello.capacity),
    waiting: @queue.Queue([]),
    out: @aqueue.Queue(kind=Blocking(100)),
    generation: 0,
    role: "stereo",
    acoustic_delay_us: 0,
    audio_latency_us: 0,
    available: true,
    ready_at: 0L,
    drops: 0,
    closed: false,
    volume: 100,
    pending_volume: None,
    pending_mute: None,
    muted: false,
    state: "synchronizing",
  }
}

///|
/// Run the v1 player endpoint, clock responder and PCM broadcaster together.
/// The HTTP listener is consumed by the request loop. The caller owns the
/// UDP socket and closes both sockets on setup errors. Use run for automatic cleanup.
pub async fn serve(
  http : @http.Server,
  udp : @socket.UdpServer,
  server_id~ : String = "moonplay-local",
  name~ : String = "moonplay",
  source_path? : String,
  pcm? : PcmSource,
  state_path? : String,
  discovery_name? : String,
  control_token? : String,
  device_token? : String,
  on_ready~ : (Listening) -> Unit raise = _ => (),
  await_stop? : async () -> Unit,
) -> Unit {
  let access = Access::new(http.addr, udp.addr, control_token, device_token)
  let hello_message = greeting(udp.addr.port(), server_id, name)
  let source = match (source_path, pcm) {
    (None, None) => None
    (Some(path), None) => Some(Source::open(path))
    (None, Some(clip)) => Some(Source::from_pcm(clip))
    (Some(_), Some(_)) => fail("choose one audio source")
  }
  defer (if source is Some(w) { w.close() })
  let store = match state_path {
    None => None
    Some(path) => Some(StateStore::open(path, source_path, source))
  }
  defer (if store is Some(s) { s.close() })
  let multi = match store {
    None => Multiroom::new(source, @transport.now_us())
    Some(s) => s.load(source, @transport.now_us())
  }
  @async.with_task_group() <| group => {
    for _, room in multi.rooms {
      multi.start_room(room, group)
    }
    group.spawn_bg(() => multi.reflect(udp))
    fn ready() -> Unit raise {
      on_ready({ http: http.addr, udp: udp.addr, })
      if await_stop is Some(wait) {
        group.spawn_bg(() => {
          wait()
          group.return_immediately(())
        })
      }
    }
    if discovery_name is Some(label) {
      group.spawn_bg(() => {
        @discovery.respond(
          http.addr,
          label,
          bearer=access.device is Some(_),
          server_id~,
          on_ready=ready,
        )
      })
    } else {
      ready()
    }
    group.spawn_bg(() => {
      for ;; {
        @async.sleep(500)
        let now = @transport.now_us() - multi.origin
        for _, room in multi.rooms {
          room.expire(now)
        }
      }
    })
    http.run_forever(max_connections=64, allow_failure=true) <| ((
      request,
      body,
      conn,
    ) => {
      if request.path != "/healthz" {
        if !same_origin(request) {
          return conn.send_response(403, "Forbidden")
        }
        if !access.authorized(request) {
          return conn.send_response(401, "Unauthorized", extra_headers={
            "WWW-Authenticate": "Bearer",
          })
        }
      }
      match (request.meth, request.path) {
        (Get, "/healthz") => {
          conn.send_response(200, "OK")
          conn.write("ok\n")
        }
        (Get, "/api/v1/snapshot") =>
          reply_json(
            conn,
            200,
            "OK",
            multi.snapshot(@transport.now_us() - multi.origin),
            revision=multi.revision,
          )
        (Post | Put | Patch | Delete, _) =>
          multi.control(request, body, conn, group)
        (Get, path) if path == @core.WS_PATH => {
          let ws = @websocket.from_http_server(request, conn)
          defer ws.close()
          multi.session(ws, conn.client_addr(), hello_message)
        }
        _ => conn.send_response(404, "Not Found")
      }
    })
  }
}
