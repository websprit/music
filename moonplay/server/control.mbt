///|
async fn reply_json(
  conn : @http.ServerConnection,
  code : Int32,
  reason : String,
  data : Json,
  revision? : Int64,
) -> Unit {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/json",
  }
  if revision is Some(n) {
    headers["ETag"] = "\"\{n}\""
  }
  conn.send_response(code, reason, extra_headers=headers)
  conn.write(data.stringify() + "\n")
}

///|
async fn read_command(body : &@io.Reader) -> Json {
  let buf = @buffer.Buffer()
  while body.read_some(max_len=4097 - buf.length()) is Some(bytes) {
    buf.write_bytesview(bytes)
    guard buf.length() <= 4096 else { fail("control body too large") }
  }
  @json.parse(
    @utf8.decode(buf.to_bytes()),
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
}

///|
fn Player::update_state(
  self : Player,
  msg : @core.Message,
  now~ : Int64 = 0L,
) -> Unit {
  let was_available = self.available
  self.ready_at = 0L
  let state = msg.payload.get("player")
  match msg.payload.get("available") {
    Some(True) => self.available = true
    Some(False) => self.available = false
    _ =>
      match state {
        Some({ "state": "external_source", .. }) => self.available = false
        Some({ "state": "synchronized" | "synchronizing", .. }) =>
          self.available = true
        _ => ()
      }
  }
  if !self.available {
    self.waiting.clear()
  }
  if was_available != self.available && self.audio() {
    self.session.changes += 1
    self.flush()
    self.send_control({
      kind: "stream/clear",
      payload: { "roles": ["player"] },
    })
  }
  if state is Some(Object(fields)) {
    let mut report = self.reported
    if fields.get("disruptions") is Some(raw) {
      let n : Int32 = @json.from_json(raw) catch { _ => -1 }
      if n >= 0 {
        if n > self.disruptions {
          self.pressure = true
        }
        self.disruptions = n
      }
    }
    if fields.get("channel_role") is Some(String(role)) &&
      @core.normalize_channel_role(role) is Some(v) {
      report = { ..report, role: Some(v), }
      if acknowledged(self.pending_role, v, now) {
        self.pending_role = None
        self.role = v
      }
    }
    if fields.get("acoustic_delay_us") is Some(raw) {
      let n = delay_value(raw, -1)
      if n >= 0 {
        report = { ..report, delay: Some(n), }
      }
      if n >= 0 && acknowledged(self.pending_delay, n, now) {
        self.acoustic_delay_us = n
        self.pending_delay = None
      }
    }
    if fields.get("audio_latency_us") is Some(raw) {
      let latency = delay_value(raw, self.audio_latency_us)
      if latency != self.audio_latency_us {
        self.session.changes += 1
      }
      self.audio_latency_us = latency
    }
    if fields.get("volume") is Some(v) {
      let n : Int32 = @json.from_json(v) catch { _ => -1 }
      if n >= 0 && n <= 100 {
        report = { ..report, volume: Some(n), }
      }
      if n >= 0 && n <= 100 && acknowledged(self.pending_volume, n, now) {
        self.pending_volume = None
        self.volume = n
      }
    }
    if fields.get("muted") is Some(raw) && raw is (True | False) {
      let muted = raw is True
      report = { ..report, muted: Some(muted), }
      if acknowledged(self.pending_mute, muted, now) {
        self.pending_mute = None
        self.muted = muted
      }
    }
    self.reported = report
    if fields.get("state") is Some(String(value)) {
      self.state = value
    }
  }
}

///|
fn Room::speaker_snapshot(self : Room) -> Json {
  let speakers : Map[String, Json] = Map([])
  for id, p in self.players {
    if p.closed {
      continue
    }
    speakers[id] = {
      "speaker_id": Json(id),
      "id": Json(id),
      "name": Json(p.name),
      "roles": Json(p.roles),
      "codec": Json(p.format.codec),
      "channel_role": Json(p.role),
      "group_id": Json(self.id),
      "acoustic_delay_us": Json(p.acoustic_delay_us),
      "audio_latency_us": Json(p.audio_latency_us),
      "buffer_capacity_bytes": Json(p.advertised_capacity),
      "online": true,
      "reported": p.reported.json(),
      "pending_commands": p.pending_commands(),
      "available": Json(p.available),
      "volume": Json(p.volume),
      "muted": Json(p.muted),
      "state": Json(p.state),
      "format": Json(p.format),
    }
  }
  for id, _ in self.configured {
    if !speakers.contains(id) {
      speakers[id] = {
        "id": Json(id),
        "speaker_id": Json(id),
        "group_id": Json(self.id),
        "online": false,
      }
    }
  }
  Json::object(speakers)
}

///|
fn delay_value(raw : Json, fallback : Int32) -> Int32 {
  let n : Int32 = @json.from_json(raw) catch { _ => return fallback }
  if n >= 0 && n <= 5000000 {
    n
  } else {
    fallback
  }
}
