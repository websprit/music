///|
priv struct Hello {
  id : String
  name : String
  capacity : Int32
  format : @core.AudioFormat
}

///|
/// Prefer the native rate, then integer downsampling, then integer upsampling.
/// Within one rate, prefer the largest supported sample size.
fn rate_score(rate : Int32, source : Int32, bits : Int32) -> Int32 {
  if rate == source {
    return 30000000 + bits
  }
  if source % rate == 0 {
    return 20000000 + rate * 32 + bits
  }
  if rate % source == 0 {
    return 10000000 - rate * 32 + bits
  }
  0
}

///|
fn parse_hello(
  message : @core.Message,
  sample_rate : Int32,
  opus : Bool,
) -> Hello raise {
  guard message.kind == "client/hello" &&
    message.payload
    is {
      "client_id": String(id),
      "name": String(name),
      "version": 1,
      "supported_roles": Array(roles),
      ..
    } &&
    validated_id(id) == id &&
    !name.is_empty() &&
    @utf8.encode(name).length() <= 256 &&
    roles.length() <= 20 &&
    !roles.is_empty() else {
    fail("expected client/hello")
  }
  if !roles.contains("player@v1") {
    return {
      id,
      name,
      capacity: 0,
      format: { codec: "pcm", sample_rate: 48000, bit_depth: 16, channels: 2, },
    }
  }
  let support = message.payload.get_or_default(
    "player@v1_support",
    message.payload.get_or_default("player_support", Json::null()),
  )
  guard support is Object(fields) &&
    fields.get("supported_formats") is Some(Array(formats)) else {
    fail("missing player formats")
  }
  let capacity : Int32 = @json.from_json(
    fields.get_or_default("buffer_capacity", 0),
  )
  // Allow one playing chunk and one arriving chunk, including wire headers.
  let mut selected : @core.AudioFormat? = None
  let mut best = -1
  guard formats.length() <= 100 && capacity >= 0 else {
    fail("invalid capabilities")
  }
  for item in formats {
    let format : @core.AudioFormat = @json.from_json(item)
    if selected is Some(prev) && prev.codec != format.codec {
      continue
    }
    if opus &&
      format == @core.opus_format() &&
      (capacity == 0 || capacity >= 2 * (4000 + 9)) {
      return { id, name, capacity, format, }
    }
    let pcm : @core.AudioFormat = { ..format, codec: "pcm", }
    if (format.codec is ("pcm" | "flac") && pcm.is_playable()) ||
      (
        format.is_pcm() &&
        @core.playback_rates().contains(format.sample_rate) &&
        format.bit_depth is (16 | 24)
      ) {
      let bytes = format.sample_rate /
        50 *
        format.channels *
        (format.bit_depth / 8) +
        9 +
        (if format.codec == "flac" { 18 } else { 0 })
      if capacity != 0 && capacity < 2 * bytes {
        continue
      }
      let score = rate_score(format.sample_rate, sample_rate, format.bit_depth)
      if score > best {
        best = score
        selected = Some(format)
      }
    }
  }
  guard selected is Some(format) else { fail("no compatible format") }
  { id, name, capacity, format, }
}

///|
fn greeting(
  port : Int32,
  server_id : String,
  name : String,
) -> @core.Message raise {
  for text in [server_id, name] {
    guard !text.trim().is_empty() &&
      @utf8.encode(text).length() <= 128 &&
      !text.iter().any(c => c.is_control()) else {
      fail("invalid server id or name")
    }
  }
  {
    kind: "server/hello",
    payload: {
      "server_id": Json(server_id),
      "name": Json(name),
      "version": 1,
      "active_roles": ["player@v1"],
      "connection_reason": "playback",
      "udp_sync_port": Json(port),
    },
  }
}

///|
fn start_message(
  format : @core.AudioFormat,
  role : String,
) -> @core.Message raise {
  let player : Map[String, Json] = {
    "codec": Json(format.codec),
    "sample_rate": Json(format.sample_rate),
    "channels": Json(format.channels),
    "bit_depth": Json(format.bit_depth),
    "channel_role": Json(role),
  }
  if format.codec == "flac" {
    let stream = @flac.Stream::new({ ..format, codec: "pcm", })
    player["codec_header"] = Json(stream.codec_header())
  }
  { kind: "stream/start", payload: { "player": Json::object(player) }, }
}

///|
fn Room::group_message(self : Room) -> @core.Message {
  {
    kind: "group/update",
    payload: {
      "group_id": Json(self.id),
      "group_name": Json(self.name),
      "current_metadata": self.track.metadata,
      "calibrating": Json(self.measuring),
      "playback_state": Json(self.timeline.state.label()),
    },
  }
}
