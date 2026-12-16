///|
fn client_hello(id : String, bits : Int32, codec : String) -> @core.Message {
  let formats : Array[Json] = []
  if codec == "opus" {
    formats.push(Json(@core.opus_format()))
  }
  for depth in [24, 16] {
    if codec != "opus" && (bits == 0 || bits == depth) {
      for rate in @core.playback_rates() {
        let format : @core.AudioFormat = {
          codec,
          sample_rate: rate,
          channels: 2,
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
          "volume", "mute", "set_channel_role", "set_acoustic_delay",
        ],
      },
    },
  }
}

///|
fn Output::state(self : Output, playing : Bool) -> @core.Message {
  let status = if playing { "synchronized" } else { "synchronizing" }
  {
    kind: "client/state",
    payload: {
      "available": true,
      "player": {
        "state": Json(status),
        "volume": Json(self.volume),
        "muted": Json(self.muted),
        "acoustic_delay_us": Json(self.acoustic_delay_us),
        "audio_latency_us": Json(self.audio_latency_us),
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
) -> Unit {
  let mut sent_playing = false
  let mut burst = 8
  for ;; {
    @async.with_timeout(4000, () => {
      if self.started != sent_playing || self.output.dirty {
        sent_playing = self.started
        self.output.dirty = false
        ws.send_text(self.output.state(sent_playing).encode())
      }
      let t1 = @transport.now_us()
      self.sync.pending_t1 = Some(t1)
      let msg : @core.Message = {
        kind: "client/time",
        payload: { "client_transmitted": @core.time_number(t1) },
      }
      ws.send_text(msg.encode())
    })
    let interval = if burst > 1 { 25 } else { 500 }
    if burst > 1 {
      burst -= 1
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
  on_format : async (@core.AudioFormat) -> Unit,
) -> Unit {
  let mut idle = false
  for ;; {
    match @async.with_timeout(10000, () => @transport.receive(ws)) {
      Binary(frame) => self.enqueue(frame)
      Control(msg) =>
        match msg.kind {
          "server/time" => self.sync.on_time(msg, @transport.now_us())
          "server/error" => fail(msg.encode())
          "group/update" =>
            if msg.payload.get("playback_state") is Some(String(state)) {
              idle = state == "paused" || state == "stopped"
            }
          "server/command" =>
            if msg.payload.get("player") is Some(command) {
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
              let pcm : @core.AudioFormat = { ..format, codec: "pcm", }
              guard format.codec == codec &&
                pcm.is_playable() &&
                (bits == 0 || bits == pcm.bit_depth) else {
                fail("server selected an unadvertised format")
              }
              if codec == "opus" && format != @core.opus_format() {
                fail("expected stereo 48 kHz Opus")
              }
              if codec == "flac" {
                guard player is { "codec_header": String(header), .. } else {
                  fail("missing FLAC STREAMINFO")
                }
                let stream = @flac.Stream::new(pcm)
                stream.check_header(header)
                self.flac = Some(stream)
              }
              self.format = Some(pcm)
              on_format(pcm)
            }
          "stream/clear" => if for_player(msg) { self.clear() }
          "stream/end" =>
            if for_player(msg) {
              // Group pause/stop terminates the stream while keeping the session alive.
              if idle {
                self.clear()
                self.format = None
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
/// Connect to one v1 stream. A limit of zero drains until a terminal stream/end.
/// Paused or stopped groups stay connected to receive the next stream/start.
/// A bit depth of zero advertises both 24-bit and 16-bit formats.
/// on_format is called at stream/start so sinks can initialize before the first PTS.
/// Select pcm, flac or opus. All callbacks receive uncompressed stereo PCM.
/// keep_late retains complete, ordered PCM packets after a scheduler stall
/// when capturing to a file. Live speaker sinks skip expired packets.
/// max_retries is the consecutive transport retry budget (0 disables, -1
/// unlimited). Retry backoff resets after a session has delivered audio.
pub async fn receive(
  host : String,
  port : Int32,
  client_id~ : String = "moonplay-speaker",
  ws_path~ : String = @core.WS_PATH,
  limit~ : Int32 = 0,
  max_retries~ : Int32 = 0,
  keep_late~ : Bool = false,
  on_retry~ : (Int32) -> Unit = _ => (),
  bits~ : Int32 = 0,
  udp~ : Bool = true,
  codec~ : String = "pcm",
  token? : String,
  audio_latency_us~ : Int32 = 0,
  playout? : Playout,
  on_format~ : async (@core.AudioFormat) -> Unit = _ => (),
  on_pcm~ : async (@core.AudioFormat, @core.Frame) -> Unit,
) -> Report {
  guard valid_ws_path(ws_path) &&
    port > 0 &&
    port <= 65535 &&
    !client_id.is_empty() &&
    limit >= 0 &&
    max_retries >= -1 &&
    audio_latency_us >= 0 &&
    audio_latency_us <= 5000000 &&
    bits is (0 | 16 | 24) &&
    codec is ("pcm" | "flac" | "opus") &&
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
  player.output.audio_latency_us = audio_latency_us
  if codec == "opus" {
    guard @opus.Decoder::new() is Some(decoder) else {
      fail("libopus unavailable")
    }
    player.decoder = Some(decoder)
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
  let mut failures = 0
  for ;; {
    let before = progress.chunks
    try {
      return player.session(
        host,
        port,
        ws_path,
        client_id,
        bits,
        codec,
        token,
        udp,
        limit,
        progress,
        format => on_format(format) catch { err => raise OutputFailed(err) },
        (format, frame) => {
          on_pcm(format, frame) catch {
            err => raise OutputFailed(err)
          }
        },
      )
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
        @async.sleep(delay)
      }
    }
  }
}

///|
async fn Player::session(
  player : Player,
  host : String,
  port : Int32,
  ws_path : String,
  client_id : String,
  bits : Int32,
  codec : String,
  token : String?,
  udp : Bool,
  limit : Int32,
  progress : Progress,
  on_format : async (@core.AudioFormat) -> Unit,
  on_pcm : async (@core.AudioFormat, @core.Frame) -> Unit,
) -> Report {
  let url = "ws://\{host}:\{port}\{ws_path}"
  let ws = @async.with_timeout(5000, () => {
    match token {
      None => @websocket.connect(url)
      Some(secret) =>
        @websocket.connect(url, headers={
          "Authorization": @transport.bearer(secret),
        })
    }
  })
  defer ws.close()
  let advertised = @async.with_timeout(10000, () => {
    ws.send_text(client_hello(client_id, bits, codec).encode())
    guard @transport.receive(ws) is Control(hello) else {
      fail("expected server/hello")
    }
    let advertised = udp_port(hello)
    ws.send_text(player.output.state(false).encode())
    advertised
  })
  let report = @async.with_task_group() <| group => {
    if udp && advertised != 0 {
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        let addr = @socket.Addr::resolve(host, port=advertised)
        player.sync.udp_loop(addr, @core.device_hash(client_id))
      })
    }
    let finished = Completion::new()
    let writer = group.spawn(no_wait=true, () => player.write_loop(ws, finished))
    let result = @async.with_task_group() <| reading => {
      reading.spawn_bg(no_wait=true, () => {
        player.read_loop(ws, bits, codec, on_format)
      })
      player.play(limit, progress, on_pcm)
    }
    finished.finish()
    writer.wait()
    result
  }
  report
}
