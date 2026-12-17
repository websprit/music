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
    guard @async.with_timeout_opt(15000, () => self.out.get()) is Some(item) else {
      @async.with_timeout(4000, () => ws.ping())
      continue
    }
    @async.with_timeout(4000, () => {
      match item {
        Text(text) => ws.send_text(text)
        Binary(data) => ws.send_binary(data)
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
            let begin = @transport.now_us()
            ws.send_binary(wire)
            self.observe_write(@transport.now_us() - begin)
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
  tasks : @async.TaskGroup[Unit],
  expected_id? : String,
  audio_marked? : Bool,
  authenticated~ : Bool = false,
) -> Unit {
  guard self.handshakes < 64 else {
    return reject(ws, "too_many_handshakes", "all handshake slots are in use")
  }
  self.handshakes += 1
  let first = {
    defer {
      self.handshakes -= 1
    }
    @async.with_timeout(10000, () => @transport.receive(ws))
  }
  guard first is Control(message) else {
    return reject(ws, "invalid_hello", "expected client/hello")
  }
  guard message.payload is { "client_id": String(id), .. } else {
    return reject(ws, "invalid_hello", "missing client id")
  }
  if expected_id is Some(expected) && id != expected {
    return reject(
      ws, "unexpected_client_id", "speaker identity differs from configured target",
    )
  }
  if self.require_trusted_device && !self.trusted.contains(id) {
    return reject(
      ws, "untrusted_device", "device must be authorized by the app",
    )
  }
  let room = self.room_for(id)
  let hello = parse_hello(message, room.rate, room.encoder is Some(_)) catch {
    _ =>
      return reject(
        ws, "invalid_hello", "expected player@v1 with compatible audio formats",
      )
  }
  let player = Player::new(hello, peer~)
  player.audio_marked = audio_marked
  player.roles = self.roles(id, message)
  if message.payload
    is { "artwork@v1_support": { "channels": Array(channels), .. }, .. } {
    player.artwork_channels = channels
  }
  if player.roles.is_empty() {
    return reject(ws, "invalid_hello", "no authorized role")
  }
  player.supported = supported_commands(message) catch {
    _ => return reject(ws, "invalid_hello", "invalid supported_commands")
  }
  // Give a new player time to advertise its output latency before fixing
  // the first presentation timestamp. Legacy peers may omit client/state.
  player.ready_at = @transport.now_us() - self.origin + 100000L
  // Validate a replacement completely before interrupting a working player.
  // Only a token-bearing session may take over an active device identity.
  if self.player(id) is Some(old) {
    if !authenticated && !old.closed {
      return reject(ws, "duplicate_client_id", "client_id is already connected")
    }
    if !old.closed {
      old.stop()
    }
  } else if self.rooms.values().fold(init=0, (n, r) => n + r.players.length()) >=
    256 {
    return reject(ws, "too_many_clients", "all speaker slots are in use")
  }
  room.players[hello.id] = player
  defer self.disconnect(hello.id, player)
  defer player.stop()
  let welcome = { ..hello_message, payload: hello_message.payload.copy(), }
  welcome.payload["active_roles"] = Json(player.roles)
  player.out.put(Text(welcome.encode()))
  player.out.put(Text(room.group_message().encode()))
  if player.audio() {
    self.restore_device(hello.id, room, player, @transport.now_us())
    if self.equalizers.get(id) is Some(spec) {
      player.send_eq(spec)
    }
    if room.timeline.state == Playing {
      player.out.put(Text(start_message(player.format, player.role).encode()))
    }
  }
  room.notify_roles(player, @transport.now_us() - self.origin)
  player.start_visualizer()
  player.send_artwork(room.track.artwork, @transport.now_us() - self.origin)
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true, () => player.write_loop(ws, self.origin))
    for ;; {
      let incoming = @transport.receive(ws)
      if player.closed {
        break
      }
      guard incoming is Control(msg) else { continue }
      match msg.kind {
        "client/time" =>
          player.out.put(
            Time(
              msg.time("client_transmitted"),
              @transport.now_us() - self.origin,
            ),
          )
        "client/state" => player.update_state(msg, now=@transport.now_us())
        "client/command" =>
          if msg.payload.get("controller") is Some(cmd) {
            self.media_key(id, player, cmd, tasks)
          }
        "client/goodbye" => break
        _ => ()
      }
    }
  }
}

///|
fn Player::new(hello : Hello, peer? : @socket.Addr) -> Player {
  {
    session: { changes: 0, },
    reported: { volume: None, muted: None, delay: None, role: None, },
    pending_role: None,
    disruptions: 0,
    pressure: false,
    total_drops: 0,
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
    roles: ["player@v1"],
    artwork_channels: [],
    slow_writes: 0,
    worst_write: 0L,
    buffer_extra: 0L,
    supported: None,
    pending_delay: None,
    acoustic_delay_us: 0,
    audio_latency_us: 0,
    available: true,
    ready_at: 0L,
    drops: 0,
    closed: false,
    audio_marked: None,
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
  identity_path? : String,
  name~ : String = "moonplay",
  source_path? : String,
  pcm? : PcmSource,
  test_tone~ : Bool = true,
  library_root? : String,
  library_index? : String,
  probe_file? : async (String) -> Json,
  read_artwork? : async (String) -> Bytes,
  control? : LocalControl,
  outbound~ : Array[SpeakerTarget] = [],
  network_origins~ : Array[String] = [],
  decode_file? : async (String, String) -> Unit,
  clips~ : Map[String, PcmSource] = Map([]),
  state_path? : String,
  discovery_name? : String,
  control_token? : String,
  require_trusted_device~ : Bool = false,
  device_token? : String,
  on_ready~ : (Listening) -> Unit raise = _ => (),
  await_stop? : async () -> Unit,
) -> Unit {
  run_listener(
    Http(http),
    udp,
    server_id~,
    identity_path?,
    name~,
    source_path?,
    pcm?,
    test_tone~,
    library_root?,
    library_index?,
    probe_file?,
    read_artwork?,
    control?,
    outbound~,
    network_origins~,
    decode_file?,
    clips~,
    state_path?,
    discovery_name?,
    control_token?,
    require_trusted_device~,
    device_token?,
    on_ready~,
    await_stop?,
  )
}

///|
async fn run_listener(
  http : @transport.Listener,
  udp : @socket.UdpServer,
  server_id~ : String = "moonplay-local",
  identity_path? : String,
  name~ : String = "moonplay",
  source_path? : String,
  pcm? : PcmSource,
  test_tone~ : Bool = true,
  library_root? : String,
  library_index? : String,
  probe_file? : async (String) -> Json,
  read_artwork? : async (String) -> Bytes,
  control? : LocalControl,
  outbound~ : Array[SpeakerTarget] = [],
  network_origins~ : Array[String] = [],
  decode_file? : async (String, String) -> Unit,
  clips~ : Map[String, PcmSource] = Map([]),
  state_path? : String,
  discovery_name? : String,
  control_token? : String,
  require_trusted_device~ : Bool = false,
  device_token? : String,
  on_ready~ : (Listening) -> Unit raise = _ => (),
  await_stop? : async () -> Unit,
) -> Unit {
  let access = Access::new(http.addr(), udp.addr, control_token, device_token)
  guard outbound.length() <= 256 else { fail("too many speaker targets") }
  let selected : Map[String, Bool] = Map([])
  for target in outbound {
    target.check()
    guard !selected.contains(target.client_id) else {
      fail("duplicate speaker target")
    }
    selected[target.client_id] = true
  }
  let server_id = if identity_path is Some(path) {
    guard state_path != Some(path) && library_index != Some(path) else {
      fail("identity requires a separate path")
    }
    stable_id(path)
  } else {
    server_id
  }
  let hello_message = greeting(udp.addr.port(), server_id, name)
  let media = Media::open(
    library_root, network_origins, decode_file, clips, probe_file, read_artwork,
    library_index,
  )
  let initial = match (source_path, pcm) {
    (None, None) => None
    (Some(path), None) => Some(media.load_file(path, trusted=true))
    (None, Some(clip)) => Some(Track::initial(Some(Source::from_pcm(clip))))
    (Some(_), Some(_)) => fail("choose one audio source")
  }
  defer (if initial is Some(w) { w.dispose() })
  let source = if initial is Some(t) { t.source } else { None }
  let store = match state_path {
    None => None
    Some(path) => Some(StateStore::open(path, source_path, source))
  }
  defer (if store is Some(s) { s.close() })
  let multi = match store {
    None => Multiroom::new(source, @transport.now_us())
    Some(s) => s.load(source, @transport.now_us())
  }
  multi.media = media
  multi.require_trusted_device = require_trusted_device
  multi.clock_marked = @transport.prioritize_clock(udp.fd(), udp.addr.is_ipv6())
  if control is Some(host) {
    multi.events.notify = Some(host.on_event)
  }
  defer multi.close_media()
  if initial is Some(t) {
    media.initial = Some({ ..t, owned: false, temp: None, })
    for _, room in multi.rooms {
      if room.track.source is Some(_) {
        room.track = { ..t, owned: false, temp: None, }
      }
    }
  }
  multi.reopen()
  multi.tone_on_create = test_tone
  if !test_tone {
    for _, room in multi.rooms {
      if room.track.source is None && !room.track.explicit {
        room.timeline.state = Stopped
        room.track = { ..room.track, empty: true, }
      }
    }
  }
  @async.with_task_group() <| group => {
    for _, room in multi.rooms {
      multi.start_room(room, group)
    }
    group.spawn_bg(() => multi.reflect(udp))
    fn ready() -> Unit raise {
      on_ready({ http: http.addr(), udp: udp.addr, })
      let links : AppLinks = {
        access,
        greeting: hello_message,
        dialers: Map([]),
      }
      for target in outbound {
        links.dialers[target.client_id] = group.spawn(no_wait=true, () => {
          multi.dial(target, hello_message, group)
        })
      }
      if control is Some(host) {
        group.spawn_bg(no_wait=true, () => multi.serve_host(host, group, links))
      }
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
          http.addr(),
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
      let mut tune = false
      for ;; {
        @async.sleep(500)
        tune = !tune
        let now = @transport.now_us() - multi.origin
        for _, room in multi.rooms {
          room.expire(now)
          if tune {
            room.tune()
          }
          for _, p in room.players {
            room.notify_roles(p, now)
          }
        }
      }
    })
    http.listen(352) <| ((request, peer) => {
      let conn = peer.http
      let body : &@io.Reader = conn
      if request.meth == Get &&
        request.path
        is ("/" | "/ui" | "/ui/" | "/ui/app.css" | "/ui/app.js" | "/ui/mic.js") {
        return web_asset(request.path, conn)
      }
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
        (Get, "/healthz") =>
          reply_json(conn, 200, "OK", {
            "status": "ok",
            "revision": @core.time_number(multi.revision),
          })
        (Get, "/api/v1/security") =>
          reply_json(conn, 200, "OK", multi.security(access))
        (Get, "/api/v1/playlists") =>
          reply_json(
            conn,
            200,
            "OK",
            multi.public_playlists(),
            revision=multi.revision,
          )
        (Get, "/api/v1/diagnostics") =>
          reply_json(conn, 200, "OK", multi.diagnostics())
        (_, path) if path.has_prefix("/api/v1/library/") =>
          multi.library(request, body, conn, group)
        (Get, path) if path.split("/").to_array()
          is ["", "api", "v1", "groups", key, "artwork"] => {
          let id = @percent.decode(key) catch {
            _ => return conn.send_response(400, "Bad Request")
          }
          guard multi.rooms.get(id) is Some(room) else {
            return conn.send_response(404, "Not Found")
          }
          reply_artwork(conn, room.track.artwork)
        }
        (Get, path) if path.split("/").to_array()
          is ["", "api", "v1", "speakers", key, "room-eq"] => {
          let id = validated_id(@percent.decode(key)) catch {
            _ => return conn.send_response(400, "Bad Request")
          }
          reply_json(conn, 200, "OK", {
            "speaker_id": Json(id),
            "room_eq": multi.eq_for(id),
          })
        }
        (Get, path) if path == "/api/v1/events" ||
          path.has_prefix("/api/v1/events?") =>
          multi.events.subscribe(request, peer, multi.revision)
        (Get, "/api/v1/snapshot") =>
          reply_json(
            conn,
            200,
            "OK",
            multi.snapshot(@transport.now_us() - multi.origin),
            revision=multi.revision,
          )
        (Post, path) if path.has_suffix("/pcm/push") =>
          multi.push_live(request, body, conn)
        (Post | Put | Patch | Delete, _) =>
          multi.control(request, body, conn, group)
        (Get, path) if path == @core.WS_PATH => {
          if multi.handshakes >= 64 {
            return conn.send_response(503, "Busy")
          }
          let marked = peer.prioritize_audio()
          let ws = peer.upgrade(request)
          defer ws.close()
          multi.session(
            ws,
            peer.addr,
            hello_message,
            group,
            authenticated=access.device is Some(_),
            audio_marked?=marked,
          )
        }
        _ => conn.send_response(404, "Not Found")
      }
    })
  }
}
