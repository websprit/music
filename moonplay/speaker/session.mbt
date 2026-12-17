///|
fn client_hello(
  id : String,
  bits : Int32,
  codec : String,
  mono : Bool,
) -> @core.Message {
  let formats : Array[Json] = []
  if codec is ("opus" | "auto") && bits != 24 {
    formats.push(Json(@core.opus_format()))
  }
  for depth in [24, 16] {
    if codec != "opus" && (bits == 0 || bits == depth) {
      for rate in @core.playback_rates() {
        let format : @core.AudioFormat = {
          codec: if codec == "auto" {
            "pcm"
          } else {
            codec
          },
          sample_rate: rate,
          channels: if mono {
            1
          } else {
            2
          },
          bit_depth: depth,
        }
        formats.push(Json(format))
      }
    }
  }
  {
    kind: "client/hello",
    payload: {
      "client_id": Json(id),
      "name": "moonplay Speaker",
      "version": 1,
      "supported_roles": ["player@v1"],
      "player@v1_support": {
        "supported_formats": Json::array(formats),
        "buffer_capacity": 1048576,
        "supported_commands": [
          "volume", "mute", "set_channel_role", "set_acoustic_delay", "set_room_eq",
        ],
      },
    },
  }
}

///|
fn for_player(msg : @core.Message) -> Bool {
  match msg.payload.get("roles") {
    Some(Array(roles)) =>
      roles.is_empty() ||
      roles.contains("player") ||
      roles.contains("player@v1")
    None => true
    _ => false
  }
}

///|
fn udp_port(msg : @core.Message) -> Int32 raise {
  if msg.kind == "server/error" {
    if msg.payload is { "code": "duplicate_client_id", .. } {
      raise DuplicateClient(msg.encode())
    }
    fail(msg.encode())
  }
  guard msg.kind == "server/hello" &&
    msg.payload
    is {
      "version": 1,
      "active_roles": Array(roles),
      "server_id": String(_),
      "name": String(_),
      "connection_reason": "playback",
      ..
    } &&
    roles.contains("player@v1") else {
    fail("expected v1 server/hello for playback")
  }
  let port : Int32 = @json.from_json(
    msg.payload.get_or_default("udp_sync_port", 0),
  )
  guard port >= 0 && port <= 65535 else { fail("invalid UDP port") }
  port
}

///|
/// A wakeup and the next clock timer can race. Keep completion latched even
/// when the timeout wins, so no future probe waits for a consumed signal.
priv struct Completion {
  mut done : Bool
  wake : @cond_var.Cond
}

///|
fn Completion::new() -> Completion {
  { done: false, wake: @cond_var.Cond(), }
}

///|
fn Completion::finish(self : Completion) -> Unit {
  self.done = true
  self.wake.signal()
}

///|
async fn Completion::wait(self : Completion, interval : Int32) -> Bool {
  if !self.done {
    ignore(@async.with_timeout_opt(interval, () => self.wake.wait()))
  }
  self.done
}

///|
async fn Player::write_loop(
  self : Player,
  ws : @websocket.Conn,
  finished : Completion,
  on_format : async (@core.AudioFormat) -> Unit,
) -> Unit {
  let mut sent_playing = false
  let mut next_status = 0L
  let mut burst = 8
  let mut next_time = 0L
  for ;; {
    @async.with_timeout(4000, () => {
      self.poll_host(ws, on_format)
      let sampled = @transport.now_us()
      if self.started != sent_playing ||
        self.output.dirty ||
        sampled >= next_status {
        sent_playing = self.started
        self.output.mark_sent()
        next_status = sampled + 1000000L
        let status = self.output.state(sent_playing)
        if status.payload.get("player") is Some(Object(values)) {
          values["disruptions"] = Json(
            self.concealed + self.late + self.queue_overruns + self.playout_cuts,
          )
        }
        ws.send_text(status.encode())
      }
      let t1 = @transport.now_us()
      if t1 < next_time {
        return
      }
      next_time = t1 + (if burst > 1 { 25000L } else { 500000L })
      if burst > 1 {
        burst -= 1
      }
      ws.send_text(self.sync.begin_ws(t1).encode())
    })
    let interval = if self.host is Some(_) {
      10
    } else {
      ((next_time - @transport.now_us() + 999L) / 1000L)
      .clamp(min=1L, max=500L)
      .to_int()
    }
    if finished.wait(interval) {
      break
    }
  }
  // Serialize goodbye with client/time and client/state. A second sender
  // must never start a frame while the previous write is still in progress.
  @async.with_timeout(1000, () => {
    let goodbye : @core.Message = {
      kind: "client/goodbye",
      payload: { "reason": "shutdown" },
    }
    ws.send_text(goodbye.encode())
    ws.send_close()
  }) catch {
    err => if @async.is_being_cancelled() { raise err }
  }
}

///|
async fn Player::read_loop(
  self : Player,
  ws : @websocket.Conn,
  bits : Int32,
  codec : String,
  continuous : Bool,
  on_format : async (@core.AudioFormat) -> Unit,
) -> Unit {
  let mut idle = false
  for ;; {
    match
      @async.with_timeout(10000, () => {
        @transport.receive(ws, artwork=self.host is Some(_))
      }) {
      Binary(frame) => self.enqueue(frame)
      Control(msg) => {
        if self.host is Some(host) && msg.kind != "server/time" {
          (host.on_event)(msg)
        }
        match msg.kind {
          "server/time" => self.sync.on_time(msg, @transport.now_us())
          "server/error" => {
            if msg.payload is { "code": "forbidden" | "invalid_command", .. } &&
              self.host is Some(_) {
              if msg.payload is { "code": "forbidden", .. } {
                self.controls = false
              }
              continue
            }
            fail(msg.encode())
          }
          "group/update" =>
            if msg.payload.get("playback_state") is Some(String(state)) {
              idle = state == "paused" || state == "stopped"
            }
          "server/command" =>
            if msg.payload.get("player") is Some(command) {
              if command is { "command": "set_room_eq", "room_eq": eq, .. } {
                self.configure_eq(
                  eq,
                  if self.format is Some(fmt) {
                    fmt.sample_rate
                  } else {
                    48000
                  },
                ) catch {
                  _ => continue
                }
                continue
              }
              let cmd = @core.PlayerCommand::decode(command) catch {
                _ => continue
              }
              let rate = if self.format is Some(fmt) && self.started {
                fmt.sample_rate
              } else {
                0
              }
              self.output.command(cmd, rate)
            }
          "stream/start" =>
            if msg.payload.get("player") is Some(player) {
              idle = false
              let format : @core.AudioFormat = @json.from_json(player)
              self.clear()
              if player is { "channel_role": String(role), .. } &&
                @core.normalize_channel_role(role) is Some(value) {
                self.output.set_role(value, 0)
              }
              let pcm : @core.AudioFormat = {
                ..format,
                codec: "pcm",
                channels: 2,
              }
              guard (
                  format.codec == codec ||
                  (codec == "auto" && format.codec is ("pcm" | "opus"))
                ) &&
                format.channels == (if self.mono { 1 } else { 2 }) &&
                pcm.is_playable() &&
                (bits == 0 || bits == pcm.bit_depth) else {
                fail("server selected an unadvertised format")
              }
              self.decoder = None
              self.flac = None
              if format.codec == "opus" && format != @core.opus_format() {
                fail("expected stereo 48 kHz Opus")
              }
              if format.codec == "opus" {
                guard @opus.Decoder::new() is Some(decoder) else {
                  fail("Opus decoder unavailable")
                }
                self.decoder = Some(decoder)
              }
              if format.codec == "flac" {
                guard player is { "codec_header": String(header), .. } else {
                  fail("missing FLAC STREAMINFO")
                }
                let stream = @flac.Stream::new(pcm)
                stream.check_header(header)
                self.flac = Some(stream)
              }
              self.format = Some(pcm)
              self.configure_eq(self.room_eq, pcm.sample_rate)
              if self.request_focus is Some(acquire) {
                // A denied request releases the output but keeps the clock,
                // metadata and the current format for an explicit re-grant.
                if !self.output.lost {
                  if acquire() {
                    on_format(pcm)
                  } else {
                    self.focus("lost", 0.0)
                  }
                }
              } else {
                on_format(pcm)
              }
            }
          "stream/clear" => if for_player(msg) { self.clear() }
          "stream/end" =>
            if for_player(msg) {
              // A new track may start after the previous stream has ended.
              if idle || continuous {
                self.clear()
                self.format = None
                self.flac = None
              } else {
                self.queue.put(None)
                break
              }
            }
          _ => ()
        }
      }
    }
  }
}

///|
/// Only a path on the explicitly configured host may be overridden.
fn valid_ws_path(path : String) -> Bool {
  guard path.length() <= 256 && path.strip_prefix("/") is Some(rest) else {
    return false
  }
  rest
  .split("/")
  .all(part => {
    !part.is_empty() &&
    part != "." &&
    part != ".." &&
    part
    .iter()
    .all(c => {
      c.is_ascii_alphabetic() ||
      c.is_ascii_digit() ||
      c is ('-' | '_' | '.' | '~')
    })
  })
}

///|
/// With limit=0, stay connected across track endings and group transfers.
/// Set continuous=false to drain a single capture until stream/end.
/// Paused or stopped groups stay connected to receive the next stream/start.
/// A bit depth of zero advertises both 24-bit and 16-bit formats.
/// on_format is called at stream/start so sinks can initialize before the first PTS.
/// With request_focus, denial keeps the sink closed until device.poll returns
/// full or duck. Re-grant opens the latest format before any PCM is delivered.
/// Select pcm, flac, opus or auto (prefer Opus, fall back to PCM).
/// All callbacks receive uncompressed stereo PCM.
/// keep_late retains complete, ordered PCM packets after a scheduler stall
/// when capturing to a file. Live speaker sinks skip expired packets.
/// max_retries is the consecutive transport retry budget (0 disables, -1
/// unlimited). Retry backoff resets after a session has delivered audio.
/// Use host="auto" with auto_discovery to follow a sender across IP changes.
/// Set network_generation to a negative number while offline and increment
/// the online value on interface changes. state_path is private to one device.
pub async fn receive(
  host : String,
  port : Int32,
  client_id~ : String = "moonplay-speaker",
  ws_path~ : String = @core.WS_PATH,
  limit~ : Int32 = 0,
  continuous? : Bool,
  max_retries~ : Int32 = 0,
  keep_late~ : Bool = false,
  on_retry~ : (Int32) -> Unit = _ => (),
  bits~ : Int32 = 0,
  udp~ : Bool = true,
  codec~ : String = "pcm",
  mono~ : Bool = false,
  token? : String,
  listen~ : Bool = false,
  discovery_name? : String,
  auto_discovery? : AutoDiscovery,
  network_generation? : () -> Int32,
  state_path? : String,
  on_listening~ : (@socket.Addr) -> Unit = _ => (),
  audio_latency_us~ : Int32 = 0,
  playout? : Playout,
  device? : Device,
  request_focus? : () -> Bool,
  on_format~ : async (@core.AudioFormat) -> Unit = _ => (),
  on_pcm~ : async (@core.AudioFormat, @core.Frame) -> Unit,
) -> Report {
  guard (request_focus is None || device is Some(_)) &&
    valid_ws_path(ws_path) &&
    (port > 0 || ((listen || host == "auto") && port == 0)) &&
    (host == "auto") == (auto_discovery is Some(_)) &&
    port <= 65535 &&
    !client_id.is_empty() &&
    client_id.trim() == client_id &&
    !client_id.iter().any(c => c.is_control()) &&
    @utf8.encode(client_id).length() <= 128 &&
    (discovery_name is None || (listen && ws_path == @core.WS_PATH)) &&
    limit >= 0 &&
    max_retries >= -1 &&
    audio_latency_us >= 0 &&
    audio_latency_us <= 5000000 &&
    bits is (0 | 16 | 24) &&
    codec is ("pcm" | "flac" | "opus" | "auto") &&
    (!mono || codec == "pcm") &&
    !(codec == "opus" && bits == 24) else {
    fail("invalid player configuration")
  }
  if playout is Some(p) && (p.lead_us < 0L || p.lead_us > 100000L) {
    fail("invalid playout lead time")
  }
  guard !keep_late || playout is None else {
    fail("cannot retain late audio on a playout device")
  }
  let player = Player::new(playout?, keep_late~)
  player.mono = mono
  player.host = device
  player.request_focus = request_focus
  player.output.set_latency(audio_latency_us)
  let codec = if codec is ("auto" | "opus") &&
    (bits == 24 || @opus.Decoder::new() is None) {
    if codec == "opus" {
      fail("libopus unavailable")
    }
    "pcm"
  } else {
    codec
  }
  guard !host.is_empty() &&
    host
    .iter()
    .all(c => {
      c.is_ascii_alphabetic() ||
      c.is_ascii_digit() ||
      c is ('.' | '-' | '_' | ':' | '[' | ']')
    }) else {
    fail("expected a hostname or IP address")
  }
  let progress = Progress::new()
  if auto_discovery is Some(auto) {
    guard !listen &&
      ws_path == @core.WS_PATH &&
      (token is None || auto.accept is Some(_)) else {
      fail("automatic discovery with a token requires endpoint approval")
    }
  }
  let store = if state_path is Some(path) {
    Some(SpeakerStore::open(path, client_id, player))
  } else {
    None
  }
  defer (if store is Some(s) { s.close() })
  let auth = if token is Some(raw) {
    Some(@transport.bearer(raw))
  } else {
    None
  }
  async fn connect() -> Report {
    let mut expected_id = None
    async fn exchange(ws : @websocket.Conn, peer : String) -> Report {
      player.session(
        ws,
        peer,
        expected_id,
        client_id,
        bits,
        codec,
        udp,
        if listen {
          Some(host)
        } else {
          None
        },
        limit,
        continuous.unwrap_or(limit == 0),
        progress,
        format => on_format(format) catch { err => raise OutputFailed(err) },
        (format, frame) => {
          on_pcm(format, frame) catch {
            err => raise OutputFailed(err)
          }
        },
      )
    }
    if listen {
      return passive(
        host, port, ws_path, auth, client_id, discovery_name, on_listening, exchange,
      )
    }
    let (target, target_port) = if auto_discovery is Some(auto) {
      let endpoints = @discovery.browse((auto.interface_ip)(), timeout_ms=750)
      let ep = auto.select(endpoints, player.last_sender, auth is Some(_))
      expected_id = ep.server_id
      (ep.host, ep.port)
    } else {
      (host, port)
    }
    let url = "ws://\{target}:\{target_port}\{ws_path}"
    let ws = @async.with_timeout(5000, () => {
      match auth {
        None => @websocket.connect(url)
        Some(header) =>
          @websocket.connect(url, headers={ "Authorization": header })
      }
    })
    defer ws.close()
    exchange(ws, target)
  }
  async fn attempt() -> Report {
    guard store is Some(s) else { return connect() }
    errdefer (@async.protect_from_cancel(() => s.save(player)) catch {
      _ => ()
    })
    let result = @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        for ;; {
          @async.sleep(1000)
          s.checkpoint(player)
        }
      })
      connect()
    }
    s.checkpoint(player)
    result
  }
  let mut failures = 0
  for ;; {
    let generation = if network_generation is Some(read) {
      let mut value = read()
      while value < 0 {
        @async.sleep(40)
        value = read()
      }
      value
    } else {
      0
    }
    let before = progress.chunks
    try {
      if while_online(network_generation, generation, attempt) is Some(result) {
        return result
      }
      failures = 0
      player.reset_session(progress)
    } catch {
      OutputFailed(err) => raise err
      err => {
        if progress.chunks > before {
          failures = 0
        }
        if @async.is_being_cancelled() ||
          !retryable(err) ||
          max_retries == failures {
          if err is DuplicateClient(data) {
            fail(data)
          }
          if err is ClockTimeout {
            fail("timed out waiting for audio clock or presentation time")
          }
          if err is SenderUnavailable {
            fail("no unique matching sender discovered")
          }
          raise err
        }
        player.reset_session(progress) catch {
          OutputFailed(cause) => raise cause
          other => raise other
        }
        let delay = retry_delay(failures)
        progress.retries += 1
        failures += 1
        on_retry(delay)
        if while_online(network_generation, generation, () => {
            @async.sleep(delay)
          })
          is None {
          failures = 0
        }
      }
    }
  }
}

///|
async fn Player::session(
  player : Player,
  ws : @websocket.Conn,
  host : String,
  expected_id : String?,
  client_id : String,
  bits : Int32,
  codec : String,
  udp : Bool,
  local_ip : String?,
  limit : Int32,
  continuous : Bool,
  progress : Progress,
  on_format : async (@core.AudioFormat) -> Unit,
  on_pcm : async (@core.AudioFormat, @core.Frame) -> Unit,
) -> Report {
  let advertised = @async.with_timeout(10000, () => {
    let intro = client_hello(client_id, bits, codec, player.mono)
    if player.host is Some(host) {
      intro.payload["name"] = Json(host.name)
      let roles = [
        "player@v1", "metadata@v1", "artwork@v1", "color@v1", "visualizer@v1",
      ]
      if host.controller {
        roles.push("controller@v1")
      }
      intro.payload["supported_roles"] = Json(roles)
      intro.payload["visualizer@v1_support"] = {
        "types": ["loudness", "peak"],
        "rate_max": 25,
      }
      intro.payload["artwork@v1_support"] = {
        "channels": [
          { "source": "album", "format": "jpeg", "width": 0, "height": 0 },
          { "source": "album", "format": "png", "width": 0, "height": 0 },
        ],
      }
    }
    ws.send_text(intro.encode())
    guard @transport.receive(ws) is Control(hello) else {
      fail("expected server/hello")
    }
    let advertised = udp_port(hello)
    guard hello.payload is { "server_id": String(id), .. } &&
      !id.trim().is_empty() &&
      @utf8.encode(id).length() <= 128 &&
      !id.iter().any(c => c.is_control()) &&
      (expected_id is None || expected_id == Some(id)) else {
      fail("unexpected sender identity")
    }
    player.last_sender = Some(id)
    player.controls = hello.payload is { "active_roles": Array(roles), .. } &&
      roles.contains("controller@v1")
    if player.host is Some(host) {
      (host.on_event)(hello)
    }
    ws.send_text(player.output.state(false).encode())
    advertised
  })
  let report = @async.with_task_group() <| group => {
    if udp && advertised != 0 {
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        let addr = @socket.Addr::resolve(host, port=advertised)
        udp_loop(player.sync, addr, @core.device_hash(client_id), local_ip)
      })
    }
    let finished = Completion::new()
    let writer = group.spawn(no_wait=true, () => {
      player.write_loop(ws, finished, on_format)
    })
    let result = @async.with_task_group() <| reading => {
      reading.spawn_bg(no_wait=true, () => {
        player.read_loop(ws, bits, codec, continuous, on_format)
      })
      player.play(limit, progress, on_pcm)
    }
    finished.finish()
    writer.wait()
    result
  }
  report
}
