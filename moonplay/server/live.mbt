///|
priv suberror StaleStream {
  StaleStream
}

///|
/// A two-second FIFO with frame-aligned writes and an independent cap on
/// the number of tiny packets. Each stream has its own cancellation epoch.
priv struct LiveInput {
  overflow : String
  timeout : Int64
  idle : Int64
  mut last : Int64
  mut expired : Bool
  mut generation : Int32
  mut waiting : Bool
  mut timeouts : Int32
  mut dropped : Int64
  mut overflows : Int32
  rate : Int32
  mut converter : Packetizer?
  channels : Int32
  width : Int32
  floating : Bool
  serial : String
  blocks : @queue.Queue[Bytes]
  mut offset : Int32
  mut buffered : Int32
  mut finished : Bool
  mut underruns : Int32
  mut received : Int64
}

///|
fn LiveInput::new(spec : Json) -> LiveInput raise {
  guard spec is Object(fields) else { fail("expected PCM options") }
  let rate : Int32 = @json.from_json(
    fields.get_or_default("sample_rate", 48000),
  )
  let channels : Int32 = @json.from_json(fields.get_or_default("channels", 2))
  let bits : Int32 = @json.from_json(fields.get_or_default("bit_depth", 16))
  let encoding : String = @json.from_json(
    fields.get_or_default("encoding", "signed"),
  )
  let overflow : String = @json.from_json(
    fields.get_or_default("overflow", "reject"),
  )
  let timeout : Int32 = @json.from_json(
    fields.get_or_default("timeout_ms", 100),
  )
  let idle : Int32 = @json.from_json(
    fields.get_or_default("idle_timeout_ms", 0),
  )
  let now = @transport.now_us()
  guard overflow is ("reject" | "wait" | "drop_oldest" | "drop_newest") &&
    timeout >= 0 &&
    timeout <= 5000 &&
    idle >= 0 &&
    idle <= 86400000 &&
    input_rate(rate) &&
    channels >= 1 &&
    channels <= 8 &&
    bits is (16 | 24 | 32) &&
    (encoding == "signed" || (bits == 32 && encoding == "float")) else {
    fail("invalid live PCM profile")
  }
  {
    rate,
    channels,
    width: bits / 8,
    floating: encoding == "float",
    serial: now.to_string() + @random.int32(limit=1000000000).to_string(),
    converter: if rate % 50 == 0 {
      None
    } else {
      Some(Packetizer::new(rate))
    },
    overflow,
    timeout: timeout.to_int64() * 1000L,
    idle: idle.to_int64() * 1000L,
    last: now,
    generation: 0,
    waiting: false,
    expired: false,
    dropped: 0L,
    overflows: 0,
    timeouts: 0,
    blocks: @queue.Queue([]),
    offset: 0,
    buffered: 0,
    finished: false,
    underruns: 0,
    received: 0L,
  }
}

///|
fn LiveInput::info(self : LiveInput) -> Json {
  {
    "stream_id": Json(self.serial),
    "sample_rate": Json(self.rate),
    "channels": Json(self.channels),
    "playback_sample_rate": Json(self.playback_rate()),
    "bit_depth": Json(self.width * 8),
    "float": Json(self.floating),
    "buffered_frames": Json(self.buffered / (self.width * self.channels)),
    "overflow": Json(self.overflow),
    "overflows": Json(self.overflows),
    "timeouts": Json(self.timeouts),
    "dropped_frames": @core.time_number(self.dropped),
    "idle_expired": Json(self.expired),
    "underruns": Json(self.underruns),
    "received_frames": @core.time_number(self.received),
    "finished": Json(self.finished),
  }
}

///|
fn LiveInput::expire(self : LiveInput, now : Int64) -> Unit {
  if !self.finished && self.idle > 0L && now - self.last >= self.idle {
    self.finished = true
    self.expired = true
    self.timeouts += 1
  }
}

///|
fn LiveInput::skip(self : LiveInput, n : Int32) -> Unit {
  self.offset += n
  self.buffered -= n
  if self.blocks.peek() is Some(data) && self.offset == data.length() {
    self.offset = 0
    ignore(self.blocks.pop())
  }
}

///|
/// HTTP and app clients get the same atomic decisions. A producer waiting
/// for space must never inject old PCM after flush, end or replacement.
async fn Multiroom::accept_live(
  self : Multiroom,
  id : String,
  token : String?,
  data : Bytes,
) -> (Int32, Json) {
  guard self.rooms.get(id) is Some(room) &&
    room.track.live is Some(live) &&
    token == Some(live.serial) else {
    return (409, { "code": "stale_stream" })
  }
  let stride = live.width * live.channels
  let n = data.length()
  let capacity = live.rate * stride * 2
  let gen = live.generation
  let start = @transport.now_us()
  live.expire(start)
  if live.finished {
    return (409, { "code": "stale_stream" })
  }
  if n == 0 || n % stride != 0 || n > 1048576 {
    return (400, { "code": "invalid_frame" })
  }
  if live.waiting {
    return (429, { "code": "writer_busy" })
  }
  let mut chunk = data
  if n + live.buffered > capacity || live.blocks.length() >= 4096 {
    live.overflows += 1
    match live.overflow {
      "wait" if n <= capacity => {
        live.waiting = true
        defer {
          live.waiting = false
        }
        while live.buffered + n > capacity || live.blocks.length() >= 4096 {
          if @transport.now_us() - start >= live.timeout {
            live.timeouts += 1
            return (429, { "code": "write_timeout", "live": live.info() })
          }
          @async.sleep(2)
          live.expire(@transport.now_us())
          guard self.rooms.get(id) is Some(active) &&
            active.track.live is Some(input) &&
            token == Some(input.serial) &&
            live.generation == gen &&
            !live.finished else {
            return (409, { "code": "stale_stream" })
          }
        }
      }
      "drop_newest" => {
        live.dropped += (n / stride).to_int64()
        live.last = start
        return (200, live.info())
      }
      "drop_oldest" => {
        while (live.buffered + n > capacity || live.blocks.length() >= 4096) &&
              live.blocks.peek() is Some(head) {
          let left = head.length() - live.offset
          let take = if live.blocks.length() >= 4096 {
            left
          } else {
            left.min(live.buffered + n - capacity)
          }
          live.skip(take)
          live.dropped += (take / stride).to_int64()
        }
        if n > capacity {
          live.dropped += ((n - capacity) / stride).to_int64()
          chunk = data[n - capacity:].to_owned()
        }
      }
      _ => return (429, { "code": "buffer_full", "live": live.info() })
    }
  }
  live.last = @transport.now_us()
  live.blocks.push(chunk)
  live.buffered += chunk.length()
  live.received += (chunk.length() / stride).to_int64()
  (200, live.info())
}

///|
fn LiveInput::flush(self : LiveInput) -> Unit {
  self.generation += 1
  if self.converter is Some(_) {
    self.converter = Some(Packetizer::new(self.rate))
  }
  self.blocks.clear()
  self.buffered = 0
  self.offset = 0
}

///|
fn LiveInput::playback_rate(self : LiveInput) -> Int32 {
  if self.converter is Some(_) {
    48000
  } else {
    self.rate
  }
}

///|
fn LiveInput::chunk(self : LiveInput) -> Array[Int32] {
  match self.converter {
    None => self.read_frames(self.rate / 50)
    Some(lane) => lane.convert(self.read_frames(lane.count()))
  }
}

///|
fn LiveInput::read_frames(self : LiveInput, frames : Int32) -> Array[Int32] {
  let length = frames * self.channels * self.width
  let out = @buffer.Buffer(capacity=length)
  while out.length() < length && self.blocks.peek() is Some(data) {
    let take = (length - out.length()).min(data.length() - self.offset)
    out.write_bytesview(data[self.offset:self.offset + take])
    self.skip(take)
  }
  if out.length() < length {
    if !self.finished {
      self.underruns += 1
    }
    out.write_bytesview(Bytes::make(length - out.length(), 0))
  }
  let bytes = out.to_bytes()
  let samples = Array::makei(length / self.width, i => {
    let end = (i + 1) * self.width
    pcm_sample(bytes, end, self.width, self.floating)
  })
  stereo(samples, self.channels)
}

///|
async fn read_bounded(reader : &@io.Reader, limit : Int32) -> Bytes {
  let out = @buffer.Buffer()
  while reader.read_some(max_len=(limit + 1 - out.length()).min(65536))
        is Some(b) {
    out.write_bytesview(b)
    guard out.length() <= limit else { fail("payload exceeds limit") }
  }
  out.to_bytes()
}

///|
async fn Multiroom::push_live(
  self : Multiroom,
  request : @http.Request,
  body : &@io.Reader,
  conn : @http.ServerConnection,
) -> Unit {
  guard request.path.split("/").to_array()
    is ["", "api", "v1", "groups", raw, "pcm", "push"] else {
    return conn.send_response(404, "Not Found")
  }
  guard request.headers.get("content-type") == Some("application/octet-stream") else {
    return conn.send_response(415, "Unsupported Media Type")
  }
  let data = @async.with_timeout(4000, () => read_bounded(body, 1048576)) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      return conn.send_response(400, "Bad Request")
    }
  }
  let id = @percent.decode(raw) catch {
    _ => return conn.send_response(400, "Bad Request")
  }
  let (status, reply) = self.accept_live(
    id,
    request.headers.get("x-stream-id"),
    data,
  )
  let reason = match status {
    200 => "OK"
    400 => "Bad Request"
    409 => "Conflict"
    _ => "Too Many Requests"
  }
  reply_json(conn, status, reason, reply)
}

///|
async fn Multiroom::finish_track(
  self : Multiroom,
  room : Room,
  group : @async.TaskGroup[Unit],
) -> Unit {
  let rev = self.revision
  ignore(self.change(Ended(room.id), { "command": "stop" }, Some(rev), group)) catch {
    StaleRevision => ()
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      room.apply(Stop, @transport.now_us() - self.origin)
      room.timeline.read_failed = true
    }
  }
}
