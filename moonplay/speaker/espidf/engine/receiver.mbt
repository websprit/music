///|
/// Single-session board player. The host owns the WebSocket and serializes every
/// call, including timer ticks. No networking runtime or threads in this lib.
#external
pub type Host

///|
extern "c" fn Host::data(self : Host) -> Bytes = "moonplay_board_read"

///|
#borrow(data)
extern "c" fn Host::emit(
  self : Host,
  kind : Int32,
  data : Bytes,
  due : Int64,
) -> Int32 = "moonplay_board_emit"

///|
fn Host::send(
  self : Host,
  kind : String,
  payload : Map[String, Json],
) -> Unit raise {
  let msg : @core.Message = { kind, payload, }
  guard self.emit(1, @utf8.encode(msg.encode()), 0L) == 0 else {
    fail("send failed")
  }
}

///|
/// Keep compressed packets in flight. The sender limits bytes, so a 48 kHz
/// Opus stream can queue many more packets than a PCM stream of the same size.
const CAPACITY = 38490

///|
priv struct Receiver {
  output : @render.Output
  sync : @clock.Sync
  hash : UInt32
  expected : String?
  flags : Int32
  packets : @queue.Queue[@core.Frame]
  mut bytes : Int32
  mut welcome : Bool
  mut streaming : Bool
  mut playing : Bool
  mut controller : Bool
  mut flac : @flac.Stream?
  mut decoder : @opus.Decoder?
  mut eq : @dsp.Processor?
  mut profile : Json
  mut udp_port : Int32
  mut seq : UInt32
  mut request : @core.SyncPacket?
  mut next_probe : Int64
  mut next_report : Int64
  mut last_reply : Int64
  mut last : Int64?
  mut disruptions : Int32
}

///|
let active : Ref[Receiver?] = Ref(None)

///|
fn Receiver::clear(self : Receiver, host : Host) -> Unit raise {
  self.packets.clear()
  self.bytes = 0
  self.last = None
  self.playing = false
  if self.eq is Some(_) {
    self.eq = Some(@dsp.Processor::new(self.profile, 48000, room_eq=true))
  }
  guard host.emit(0, b"", 0L) == 0 else { fail("flush failed") }
}

///|
fn Receiver::report(self : Receiver, host : Host) -> Unit raise {
  let msg = self.output.state(self.playing)
  if msg.payload.get("player") is Some(Object(fields)) {
    fields["disruptions"] = Json(self.disruptions)
  }
  host.send(msg.kind, msg.payload)
}

///|
fn Receiver::query(self : Receiver, host : Host, now : Int64) -> Unit raise {
  let period = if self.seq < 7U { 50000L } else { 500000L }
  self.seq += 1U
  self.next_probe = now + period
  if self.udp_port > 0 {
    let packet : @core.SyncPacket = {
      flags: @core.HEARTBEAT,
      device_hash: self.hash,
      seq: self.seq,
      t1_us: now,
      t2_us: 0L,
      t3_us: 0L,
    }
    self.request = Some(packet)
    ignore(host.emit(3, packet.encode(), self.udp_port.to_int64()))
  }
  let msg = self.sync.begin_ws(now)
  host.send(msg.kind, msg.payload)
}

///|
fn Receiver::datagram(self : Receiver, data : Bytes, now : Int64) -> Unit {
  guard self.request is Some(req) else { return }
  let reply = @core.SyncPacket::decode(data) catch { _ => return }
  if self.sync.on_udp(req, reply, now) {
    self.request = None
    self.last_reply = now
  }
}

///|
fn Receiver::start_stream(
  self : Receiver,
  host : Host,
  player : Json,
) -> Unit raise {
  guard player
    is {
      "codec": String(codec),
      "sample_rate": 48000,
      "channels": 2,
      "bit_depth": 16,
      ..
    } else {
    fail("unsupported format")
  }
  self.clear(host)
  self.flac = None
  if codec != "opus" {
    self.decoder = None
  }
  match codec {
    "pcm" => ()
    "flac" if (self.flags & 1) != 0 => {
      guard player is { "codec_header": String(header), .. } else {
        fail("missing STREAMINFO")
      }
      let stream = @flac.Stream::new({
        codec: "pcm",
        sample_rate: 48000,
        channels: 2,
        bit_depth: 16,
      })
      stream.check_header(header)
      self.flac = Some(stream)
    }
    "opus" if (self.flags & 2) != 0 => {
      if self.streaming {
        self.decoder = None
      }
      if self.decoder is None {
        self.decoder = @opus.Decoder::new()
      }
      guard self.decoder is Some(_) else { fail("no Opus decoder") }
    }
    _ => fail("unadvertised codec")
  }
  if player is { "channel_role": String(name), .. } &&
    @core.normalize_channel_role(name) is Some(role) {
    self.output.set_role(role, 0)
  }
  self.streaming = true
  if !self.output.lost && host.emit(7, b"", 0L) != 0 {
    self.output.set_focus(true, 0.0, 0)
    self.report(host)
  }
}

///|
fn Receiver::text(
  self : Receiver,
  host : Host,
  data : Bytes,
  now : Int64,
) -> Unit raise {
  let msg = @core.Message::decode(@utf8.decode(data))
  let fields = msg.payload
  if !self.welcome {
    guard msg.kind == "server/hello" &&
      fields is { "version": 1, "active_roles": Array(roles), .. } &&
      roles.contains("player@v1") else {
      fail("invalid greeting")
    }
    if self.expected is Some(id) && fields.get("server_id") != Some(Json(id)) {
      fail("unexpected sender")
    }
    self.controller = (self.flags & 32) != 0 && roles.contains("controller@v1")
    let port : Int32 = @json.from_json(
      fields.get_or_default("udp_sync_port", 0),
    )
    guard port >= 0 && port <= 65535 else { fail("invalid clock port") }
    if (self.flags & 128) == 0 {
      self.udp_port = port
    }
    self.welcome = true
    self.last_reply = now
    self.next_report = now + 1000000L
    self.query(host, now)
    self.report(host)
  } else {
    match msg.kind {
      "server/time" => {
        self.sync.on_time(msg, now)
        if self.sync.ws.last == now {
          self.last_reply = now
        }
        return
      }
      "server/command" =>
        if fields.get("player") is Some(value) {
          if value is { "command": "set_room_eq", "room_eq": spec, .. } {
            guard (self.flags & 256) != 0 else { return }
            let next = @dsp.Processor::new(spec, 48000, room_eq=true) catch {
              _ => return
            }
            self.profile = spec
            self.eq = if spec is { "enabled": false, .. } {
              None
            } else {
              Some(next)
            }
          } else {
            let cmd = @core.PlayerCommand::decode(value) catch { _ => return }
            self.output.command(cmd, if self.playing { 48000 } else { 0 })
          }
          self.report(host)
        }
      "stream/start" =>
        if fields.get("player") is Some(player) {
          self.start_stream(host, player)
        }
      "stream/end" | "stream/clear" =>
        if fields is { "roles": Array(roles), .. } &&
          !roles.is_empty() &&
          !roles.contains("player") &&
          !roles.contains("player@v1") {
          // Independent artwork and visualizer streams cannot clear audio.
        } else {
          self.clear(host)
          if msg.kind == "stream/end" {
            self.streaming = false
            self.flac = None
            self.decoder = None
          }
          self.report(host)
        }
      "server/error" =>
        match fields.get("code") {
          Some(String("forbidden")) => self.controller = false
          Some(String("invalid_command")) => ()
          _ => fail("sender error")
        }
      "server/goodbye" => fail("session ended")
      _ => ()
    }
  }
  ignore(host.emit(4, data, 0L))
}

///|
fn Receiver::key(
  self : Receiver,
  host : Host,
  code : Int32,
  n : Int32,
) -> Unit raise {
  guard self.welcome && @render.key(code, n) is Some(action) else { return }
  let media : Json = match action {
    Stop => {
      host.send("client/goodbye", { "reason": "shutdown" })
      return
    }
    Focus(mode, db) => {
      let prev = self.output.lost
      if prev != (mode == "lost") {
        self.clear(host)
      }
      self.output.set_focus(
        mode == "lost",
        @render.focus_gain(mode, db),
        if self.playing {
          480
        } else {
          0
        },
      )
      self.report(host)
      if prev || mode != "lost" || (self.flags & 64) == 0 {
        return
      }
      { "command": "pause" }
    }
    Local(cmd) => {
      self.output.command(cmd, if self.playing { 48000 } else { 0 })
      return self.report(host)
    }
    Media(cmd) => cmd
  }
  if self.controller {
    host.send("client/command", { "controller": media })
  } else {
    ignore(
      host.emit(
        4, b"{\"type\":\"client/error\",\"payload\":{\"code\":\"controller_not_granted\"}}",
        0L,
      ),
    )
  }
}

///|
fn Receiver::pop(self : Receiver) -> Unit {
  if self.packets.pop() is Some(packet) {
    self.bytes -= packet.payload.length() + 9
  }
}

///|
fn Receiver::equalize(self : Receiver, pcm : Bytes) -> Bytes {
  guard self.eq is Some(eq) else { return pcm }
  let samples = Array::makei(pcm.length() / 2, i => {
    @render.read_sample(pcm[:], 2 * i, 2) << 8
  })
  let out = @buffer.Buffer(capacity=pcm.length())
  for n in eq.process(samples) {
    @render.write_sample(out, (n >> 8).to_double(), 2)
  }
  out.to_bytes()
}

///|
fn Receiver::tick(self : Receiver, host : Host, now : Int64) -> Unit raise {
  guard now - self.last_reply <= 10000000L else { fail("lost clock") }
  guard self.welcome else { return }
  if now >= self.next_probe {
    self.query(host, now)
  }
  if now >= self.next_report {
    self.report(host)
    self.next_report = now + 1000000L
  }
  guard self.sync.current(now) is Some(clock) else { return }
  let server = clock.server_time(now)
  while self.packets.peek() is Some(frame) {
    let delta = frame.timestamp_us - self.output.advance_us() - server
    if delta > 2000L {
      break
    }
    self.pop()
    if delta < -20000L {
      self.disruptions += 1
      continue
    }
    let pcm = if self.flac is Some(stream) {
      stream.decode(frame.payload)
    } else if self.decoder is Some(opus) {
      if frame.payload.is_empty() {
        opus.conceal()
      } else {
        opus.decode(frame.payload)
      }
    } else {
      frame.payload.to_owned()
    }
    let rendered = self.output.render(
      { ..frame, payload: self.equalize(pcm)[:], },
      16,
    )
    guard host.emit(2, rendered.payload.to_owned(), now + delta) == 0 else {
      fail("PCM rejected")
    }
    if !self.playing {
      self.playing = true
      self.report(host)
    }
  }
}

///|
fn Receiver::queue(self : Receiver, frame : @core.Frame) -> Unit {
  let bytes = frame.payload.length() + 9
  while self.packets.length() >= 64 || self.bytes + bytes > CAPACITY {
    self.pop()
    self.disruptions += 1
  }
  self.packets.push(frame)
  self.last = Some(frame.timestamp_us)
  self.bytes += bytes
}

///|
fn Receiver::enqueue(self : Receiver, host : Host, data : Bytes) -> Unit raise {
  let frame = @core.Frame::decode(data)
  guard @clock.valid_time(frame.timestamp_us) else { fail("invalid timestamp") }
  if frame.kind != @core.AUDIO_CHUNK {
    if (frame.kind >= 8 && frame.kind <= 11 && (self.flags & 16) != 0) ||
      (frame.kind >= 16 && frame.kind <= 23 && (self.flags & 8) != 0) {
      ignore(
        host.emit(
          32 + frame.kind.to_int(),
          frame.payload.to_owned(),
          frame.timestamp_us,
        ),
      )
    }
    return
  }
  if self.output.lost {
    return
  }
  let size = frame.payload.length()
  guard self.streaming && size > 0 else { fail("invalid audio") }
  if self.last is Some(prev) && frame.timestamp_us <= prev {
    return
  }
  if self.decoder is Some(_) {
    guard size <= 4000 else { fail("oversized Opus") }
    if self.last is Some(prev) {
      let delta = frame.timestamp_us - prev
      if delta is (40000L | 60000L) {
        for i in 1..<(delta / 20000L).to_int() {
          self.queue({
            ..frame,
            timestamp_us: prev + i.to_int64() * 20000L,
            payload: b""[:],
          })
          self.disruptions += 1
        }
      }
    }
  } else if self.flac is Some(_) {
    guard size >= 10 && size <= 3858 else { fail("invalid FLAC size") }
  } else {
    guard size <= 3840 && size % 4 == 0 else { fail("invalid PCM") }
  }
  self.queue(frame)
}

///|
extern "c" fn Host::flags(self : Host) -> Int32 = "moonplay_board_flags"

///|
extern "c" fn Host::expected(self : Host) -> Bytes = "moonplay_board_expected"

///|
fn begin(host : Host, now : Int64, latency : Int32) -> Unit raise {
  let raw = host.data()
  let id = @utf8.decode(raw, ignore_bom=false)
  let pin = @utf8.decode(host.expected(), ignore_bom=false)
  guard raw.length() > 0 &&
    raw.length() <= 128 &&
    id.trim() == id &&
    !id.iter().any(c => c.is_control()) &&
    latency >= 0 &&
    latency <= 5000000 else {
    fail("invalid device")
  }
  let output = @render.Output::new()
  output.set_latency(latency)
  let flags = host.flags()
  let decoder = if (flags & 2) != 0 { @opus.Decoder::new() } else { None }
  let r : Receiver = {
    output,
    flags,
    decoder,
    expected: if pin.is_empty() {
      None
    } else {
      Some(pin)
    },
    sync: @clock.Sync::new(),
    hash: @core.device_hash(id),
    packets: @queue.Queue([]),
    bytes: 0,
    welcome: false,
    streaming: false,
    playing: false,
    controller: false,
    flac: None,
    eq: None,
    profile: {},
    udp_port: 0,
    seq: 0U,
    request: None,
    next_probe: now,
    next_report: now,
    last_reply: now,
    last: None,
    disruptions: 0,
  }
  let roles : Array[String] = ["player@v1"]
  let formats : Array[Json] = []
  let pcm : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
  }
  if decoder is Some(_) {
    formats.push(Json(@core.opus_format()))
  }
  if (flags & 1) != 0 {
    let flac : @core.AudioFormat = { ..pcm, codec: "flac", }
    formats.push(Json(flac))
  }
  formats.push(Json(pcm))
  let commands = ["volume", "mute", "set_channel_role", "set_acoustic_delay"]
  if (flags & 256) != 0 {
    commands.push("set_room_eq")
  }
  let payload : Map[String, Json] = {
    "client_id": Json(id),
    "version": 1,
    "name": "moonplay ESP",
    "player@v1_support": {
      "buffer_capacity": Json(CAPACITY),
      "supported_formats": Json::array(formats),
      "supported_commands": Json(commands),
    },
  }
  if (flags & 4) != 0 {
    roles.push("metadata@v1")
    roles.push("color@v1")
  }
  if (flags & 8) != 0 {
    roles.push("visualizer@v1")
    payload["visualizer@v1_support"] = {
      "types": ["loudness", "peak"],
      "rate_max": 25,
    }
  }
  if (flags & 16) != 0 {
    roles.push("artwork@v1")
    payload["artwork@v1_support"] = {
      "channels": [
        {
          "source": "album",
          "format": "jpeg",
          "width": 256,
          "height": 256,
          "max_bytes": 8183,
        },
        {
          "source": "album",
          "format": "png",
          "width": 256,
          "height": 256,
          "max_bytes": 8183,
        },
      ],
    }
  }
  if (flags & 32) != 0 {
    roles.push("controller@v1")
  }
  payload["supported_roles"] = Json(roles)
  host.send("client/hello", payload)
  active.val = Some(r)
}

///|
/// The adapter serializes timer, UDP, WebSocket and input operations.
/// Invalid UDP and mDNS datagrams are discarded without closing a session.
#export_name("moonplay_board_step")
pub fn step(host : Host, op : Int32, now : Int64, arg : Int32) -> Int32 {
  try {
    if op == 0 {
      let old = active.val
      active.val = None
      if old is Some(r) {
        r.clear(host)
      }
      return 0
    }
    if op == 7 {
      return host.emit(5, @mdns.query(), 0L)
    }
    if op == 8 {
      let endpoints = @mdns.parse_reply(
        host.data(),
        arg.reinterpret_as_uint(),
        5353,
      ) catch {
        _ => return 0
      }
      for ep in endpoints {
        if ep.server_id is Some(id) && ep.auth == "bearer" {
          ignore(host.emit(6, @utf8.encode(id), ep.port.to_int64()))
        }
      }
      return 0
    }
    guard now >= 0L && @clock.valid_time(now) else { fail("invalid timestamp") }
    if op == 1 {
      begin(host, now, arg)
      return 0
    }
    guard active.val is Some(r) else { fail("not connected") }
    match op {
      2 => r.text(host, host.data(), now)
      3 => r.enqueue(host, host.data())
      4 => r.tick(host, now)
      5 => r.datagram(host.data(), now)
      6 => if host.data()[:] is [i32le(n)] { r.key(host, arg, n) }
      _ => fail("invalid operation")
    }
    0
  } catch {
    _ => -1
  }
}
