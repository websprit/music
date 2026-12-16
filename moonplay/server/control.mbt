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
/// The local control subset queues validated commands on the same writer as
/// media. Success means queued, client/state reports the applied values.
async fn Multiroom::speaker_command(
  self : Multiroom,
  id : String,
  value : Json,
  conn : @http.ServerConnection,
) -> Unit {
  let command = @core.PlayerCommand::decode(value) catch {
    _ =>
      return reply_json(conn, 400, "Bad Request", { "code": "invalid_command" })
  }
  guard self.player(id) is Some(player) && !player.closed else {
    return reply_json(conn, 404, "Not Found", { "code": "speaker_offline" })
  }
  guard player.command(command, @transport.now_us()) else {
    return reply_json(conn, 503, "Service Unavailable", { "code": "queue_full" })
  }
  reply_json(conn, 200, "OK", {
    "speaker_id": Json(id),
    "command": command.encode(),
  })
}

///|
fn Player::update_state(
  self : Player,
  msg : @core.Message,
  now~ : Int64 = 0L,
) -> Unit {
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
  if state is Some(Object(fields)) {
    if fields.get("acoustic_delay_us") is Some(raw) {
      self.acoustic_delay_us = delay_value(raw, self.acoustic_delay_us)
    }
    if fields.get("audio_latency_us") is Some(raw) {
      self.audio_latency_us = delay_value(raw, self.audio_latency_us)
    }
    if fields.get("volume") is Some(v) {
      let n : Int32 = @json.from_json(v) catch { _ => -1 }
      if n >= 0 && n <= 100 && acknowledged(self.pending_volume, n, now) {
        self.pending_volume = None
        self.volume = n
      }
    }
    if fields.get("muted") is Some(raw) && raw is (True | False) {
      let muted = raw is True
      if acknowledged(self.pending_mute, muted, now) {
        self.pending_mute = None
        self.muted = muted
      }
    }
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
      "roles": ["player@v1"],
      "codec": Json(p.format.codec),
      "channel_role": Json(p.role),
      "group_id": Json(self.id),
      "acoustic_delay_us": Json(p.acoustic_delay_us),
      "audio_latency_us": Json(p.audio_latency_us),
      "buffer_capacity_bytes": Json(p.advertised_capacity),
      "online": true,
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
