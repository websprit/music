///|
/// The host owns the root and optional decoder. Controller requests cannot
/// choose a process, a directory outside that root or a new network origin.
priv struct Media {
  root : String?
  origins : Array[String]
  decode : (async (String, String) -> Unit)?
  probe : (async (String) -> Json)?
  picture : (async (String) -> Bytes)?
  catalog : Catalog
  mut initial : Track?
  clips : Map[String, PcmSource]
  pending : Array[Track]
}

///|
fn Media::empty() -> Media {
  {
    root: None,
    origins: [],
    decode: None,
    probe: None,
    picture: None,
    catalog: Catalog::new(None),
    initial: None,
    clips: Map([]),
    pending: [],
  }
}

///|
async fn Media::open(
  root : String?,
  origins : Array[String],
  decode : (async (String, String) -> Unit)?,
  clips : Map[String, PcmSource],
  probe : (async (String) -> Json)?,
  picture : (async (String) -> Bytes)?,
  index : String?,
) -> Media {
  let canonical = match root {
    None => None
    Some(dir) => {
      guard @fs.kind(dir) == Directory else {
        fail("expected a music directory")
      }
      Some(@fs.realpath(dir))
    }
  }
  for origin in origins {
    guard network_origin(origin) == origin else {
      fail("use an exact HTTP(S) origin")
    }
  }
  {
    root: canonical,
    origins: origins.copy(),
    decode,
    probe,
    picture,
    initial: None,
    catalog: Catalog::new(index),
    clips: clips.copy(),
    pending: [],
  }
}

///|
priv struct Track {
  source : Source?
  live : LiveInput?
  owned : Bool
  explicit : Bool
  empty : Bool
  temp : String?
  location : String?
  metadata : Json
  progress : HostProgress?
  artwork : Artwork?
  spec : Json?
}

///|
fn Track::initial(source : Source?) -> Track {
  {
    source,
    live: None,
    owned: false,
    explicit: false,
    empty: false,
    temp: None,
    location: None,
    metadata: Json::null(),
    progress: None,
    artwork: None,
    spec: None,
  }
}

///|
fn Track::silence() -> Track {
  {
    ..Track::initial(None),
    empty: true,
    explicit: true,
    spec: Some({ "kind": "none", "uri": "" }),
  }
}

///|
fn Track::public_spec(self : Track) -> Json {
  if self.empty {
    return { "kind": "none", "uri": "" }
  }
  if self.spec is Some({ "kind": "library", "uri": String(id), .. }) {
    return { "kind": "library", "uri": Json(id) }
  }
  if self.live is Some(_) {
    return { "kind": "pcm", "uri": "live" }
  }
  match self.source {
    None => { "kind": "test-tone", "uri": "tone://440" }
    Some({ input: App(_), .. }) => { "kind": "pcm", "uri": "app" }
    Some(_) if self.location is Some(url) && is_network(url) =>
      { "kind": "http", "uri": "network" }
    Some(_) => { "kind": "file", "uri": "local" }
  }
}

///|
async fn Track::dispose(self : Track) -> Unit nocancel {
  if self.owned && self.source is Some(s) {
    s.close()
  }
  if self.temp is Some(dir) {
    @fs.rmdir(dir, recursive=true, allow_missing=true)
  }
}

///|
async fn Multiroom::release_pending(self : Multiroom) -> Unit nocancel {
  for track in self.media.pending {
    track.dispose()
  }
}

///|
async fn Multiroom::close_media(self : Multiroom) -> Unit nocancel {
  for _, room in self.rooms {
    room.track.dispose()
    if room.preview is Some(p) {
      p.close()
    }
  }
}

///|
fn is_network(path : String) -> Bool {
  path.has_prefix("http://") || path.has_prefix("https://")
}

///|
fn network_origin(url : String) -> String raise {
  guard is_network(url) &&
    !url.iter().any(c => c.is_control() || c == '\\' || c == ' ') &&
    !url.contains("#") &&
    url.length() <= 4096 else {
    fail("invalid URL")
  }
  let parts = url.split("/").to_array()
  guard parts.length() >= 3 &&
    !parts[2].is_empty() &&
    parts[2]
    .iter()
    .all(c => {
      c.is_ascii_alphabetic() ||
      c.is_ascii_digit() ||
      c is ('.' | '-' | ':' | '[' | ']')
    }) else {
    fail("invalid network origin")
  }
  "\{parts[0]}//\{parts[2]}"
}

///|
async fn Media::resolve_file(self : Media, path : String) -> String {
  guard self.root is Some(root) &&
    !path.is_empty() &&
    !path.iter().any(c => c.is_control()) else {
    fail("music directory not granted")
  }
  let candidate = if @path.Path(path).is_absolute() {
    path
  } else {
    root + "/" + path
  }
  let file = @fs.realpath(candidate)
  let base = if root.has_suffix("/") || root.has_suffix("\\") {
    root
  } else {
    root + @path.sep.to_string()
  }
  guard file.has_prefix(base) && @fs.kind(file, follow_symlink=false) == Regular else {
    fail("file outside music directory")
  }
  file
}

///|
/// HTTP responses are limited, even with no Content-Length. No redirects,
/// implicit credentials or URLs passed on to a child decoder.
async fn fetch_audio(
  url : String,
  target : String,
  headers : @http.Headers,
) -> Unit {
  let file = @fs.create(target, allow_existing=false, permission=0o600)
  defer file.close()
  ignore(fetch_into(url, file, headers, 268435456))
}

///|
async fn fetch_into(
  url : String,
  file : @fs.File,
  headers : @http.Headers,
  limit : Int32,
) -> Int32 {
  guard limit > 0 else { fail("network track too large") }
  @async.with_timeout(60000, () => {
    let mut bytes = 0
    let mut expected : Int32? = None
    let mut validator : String? = None
    for _ in 0..<512 {
      let end = (bytes + 1048575).min(limit - 1)
      let request = headers.copy()
      request["Range"] = "bytes=\{bytes}-\{end}"
      request["Accept-Encoding"] = "identity"
      if validator is Some(tag) {
        request["If-Range"] = tag
      }
      let (response, body) = @http.get_stream(url, headers=request)
      defer body.close()
      let start = bytes
      let last = match response.code {
        200 if start == 0 => None
        206 => {
          guard response.headers.get("content-range") is Some(raw) &&
            raw.strip_prefix("bytes ") is Some(span) &&
            span.split_once("/") is Some((interval, size)) &&
            interval.split_once("-") is Some((first, final_byte)) else {
            fail("missing byte range")
          }
          let first = @string.parse_int(first)
          let last = @string.parse_int(final_byte)
          let total = @string.parse_int(size)
          guard first == start &&
            first <= last &&
            last <= end &&
            last < total &&
            total <= limit &&
            (expected is None || expected == Some(total)) else {
            fail("inconsistent audio range")
          }
          let tag = response.headers.get("etag")
          guard validator is None || tag == validator else {
            fail("network track changed")
          }
          if tag is Some(v) &&
            !v.has_prefix("W/") &&
            !v.iter().any(c => c.is_control()) {
            validator = tag
          }
          expected = Some(total)
          Some(last)
        }
        _ => fail("audio download rejected")
      }
      while body.read_some(max_len=65536) is Some(buffer) {
        bytes += buffer.length()
        guard bytes <= limit && (last is None || bytes <= last.unwrap() + 1) else {
          fail("network track exceeds range")
        }
        file.write(buffer)
      }
      guard bytes > start else { fail("empty audio response") }
      if last is None {
        return bytes
      }
      guard bytes == last.unwrap() + 1 else { fail("short range response") }
      if expected == Some(bytes) {
        return bytes
      }
    }
    fail("too many partial audio responses")
  })
}

///|
fn track_headers(spec : Json) -> @http.Headers raise {
  let result : @http.Headers = Map([])
  guard spec is Object(map) && map.get("http_headers") is Some(raw) else {
    return result
  }
  guard raw is Object(fields) && fields.length() <= 32 else {
    fail("invalid track request headers")
  }
  let mut size = 0
  for name, value in fields {
    let key = @http.CaseInsensitiveString(name)
    let lower = name.to_lower()
    guard !name.is_empty() &&
      name.length() <= 128 &&
      !result.contains(key) &&
      name
      .iter()
      .all(c => c.is_ascii_alphabetic() || c.is_ascii_digit() || c == '-') &&
      (
        lower
        is ("authorization" | "cookie" | "accept" | "referer" | "user-agent") ||
        lower.has_prefix("x-")
      ) &&
      value is String(text) &&
      text.iter().all(c => c.is_ascii_graphic() || c == ' ') else {
      fail("invalid track header")
    }
    size += text.length() + name.length()
    guard size <= 16384 else { fail("track headers too large") }
    result[key] = text
  }
  result
}

///|
fn saved_spec(spec : Json) -> Json {
  guard spec is Object(fields) && fields.contains("http_headers") else {
    return spec
  }
  let copy = fields.copy()
  copy.remove("http_headers")
  Json::object(copy)
}

///|
async fn Media::load_file(
  self : Media,
  path : String,
  trusted~ : Bool = false,
  for_meter~ : Bool = false,
  headers~ : @http.Headers = Map([]),
) -> Track {
  let mut temp : String? = None
  errdefer (if temp is Some(dir) {
    @fs.rmdir(dir, recursive=true, allow_missing=true)
  })
  let network = is_network(path)
  let file = if network {
    let origin = network_origin(path)
    guard trusted || self.origins.contains(origin) else {
      fail("origin not granted")
    }
    let dir = @fs.tmpdir(prefix="moonplay-url")
    temp = Some(dir)
    @async.with_timeout(120000, () => download_track(path, dir, headers))
  } else if trusted {
    guard @fs.kind(path) == Regular else { fail("expected an audio file") }
    @fs.realpath(path)
  } else {
    self.resolve_file(path)
  }
  let source = Source::open(file) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      guard self.decode is Some(convert) else { raise err }
      let dir = match temp {
        Some(d) => d
        None => @fs.tmpdir(prefix="moonplay-decode")
      }
      temp = Some(dir)
      let wav = dir + "/decoded.wav"
      convert(file, wav)
      Source::open(wav)
    }
  }
  errdefer source.close()
  let tags = if for_meter {
    Json::null()
  } else if !network && self.catalog.files.get(file) is Some(song) {
    song.metadata()
  } else {
    self.read_tags(file, network~)
  }
  let artwork = if for_meter {
    None
  } else {
    self.cover(file, tags, sidecar=!network && self.root is Some(_))
  }
  {
    ..Track::initial(Some(source)),
    owned: true,
    location: Some(if network { path } else { file }),
    temp,
    metadata: tags,
    artwork,
  }
}

///|
async fn Media::resolve(self : Media, spec : Json, initial : Source?) -> Track {
  guard spec is { "kind": String(kind), "uri": String(uri), .. } else {
    fail("expected source kind and uri")
  }
  let track = match (kind, uri) {
    ("test-tone", "tone://440") => Track::initial(None)
    ("file", "local") if initial is Some({ input: File(_), .. }) =>
      self.initial.unwrap_or(Track::initial(initial))
    ("library", _) => {
      self.ensure_library()
      guard self.catalog.tracks.get(uri) is Some(song) else {
        fail("unknown track")
      }
      self.load_file(song.file)
    }
    ("pcm", "app") if initial is Some({ input: App(_), .. }) =>
      Track::initial(initial)
    ("pcm", "live") =>
      { ..Track::initial(None), live: Some(LiveInput::new(spec)), }
    ("pcm", _) if self.clips.get(uri) is Some(clip) =>
      Track::initial(Some(Source::from_pcm(clip)))
    ("file", _) if !is_network(uri) => self.load_file(uri)
    ("url" | "http" | "https", _) if is_network(uri) =>
      self.load_file(uri, headers=track_headers(spec))
    _ => fail("unknown audio source")
  }
  self.pending.push(track)
  let metadata = if spec is { "metadata": Object(md), .. } {
    let merged = if track.metadata is Object(base) {
      base.copy()
    } else {
      Map([])
    }
    for key, value in md {
      merged[key] = value
    }
    Json::object(merged)
  } else {
    track.metadata
  }
  { ..track, explicit: true, metadata, spec: Some(spec), }
}

///|
async fn Multiroom::configure_track(
  self : Multiroom,
  room : Room,
  fields : Map[String, Json],
) -> Unit {
  if fields.get("source") is Some(spec) {
    guard !fields.contains("playlist") else {
      fail("choose source or playlist")
    }
    let track = self.media.resolve(spec, self.source)
    room.select(track)
    room.playlist = None
  } else if fields.get("playlist") is Some(raw) {
    let list = if raw is String(name) {
      guard self.playlists.get(name) is Some(saved) else {
        fail("unknown playlist")
      }
      saved
    } else {
      Playlist::parse(raw)
    }
    self.select_list(room, list)
  }
  if fields.get("metadata") is Some(md) {
    guard md is Object(_) || md is Null else { fail("expected metadata") }
    room.track = { ..room.track, metadata: md, }
  }
  if fields.get("progress") is Some(data) {
    guard room.track.live is Some(_) else {
      fail("external progress requires live PCM")
    }
    let anchor = if data is Null {
      None
    } else {
      guard data is Object(progress) else { fail("invalid progress") }
      let msg : @core.Message = { kind: "progress", payload: progress, }
      let position = msg.time("position_ms")
      let duration = msg.time("duration_ms")
      guard position >= 0L &&
        duration >= 0L &&
        position <= 9007199254740991L &&
        duration <= 9007199254740991L &&
        (duration == 0L || position <= duration) else {
        fail("invalid progress")
      }
      Some(HostProgress::{
        position,
        duration,
        anchor: room.timeline.position_ms(@transport.now_us() - room.origin),
      })
    }
    room.track = { ..room.track, progress: anchor, }
  }
  if fields.get("artwork_base64") is Some(value) {
    let cover = if value is Null {
      None
    } else {
      guard value is String(encoded) &&
        Artwork::parse(@base64.decode(encoded)) is Some(image) else {
        fail("invalid JPEG or PNG artwork")
      }
      Some(image)
    }
    room.track = { ..room.track, artwork: cover, }
  }
}

///|
priv struct HostProgress {
  position : Int64
  duration : Int64
  anchor : Int64
}

///|
fn Room::progress(self : Room, now : Int64) -> (Int64, Int64) {
  let current = self.timeline.position_ms(now)
  guard self.track.progress is Some(p) else {
    return (current, self.timeline.duration_ms())
  }
  let value = p.position + (current - p.anchor).max(0L)
  (if p.duration > 0L { value.min(p.duration) } else { value }, p.duration)
}

///|
fn Room::select(self : Room, track : Track) -> Unit {
  self.track = track
  self.rate = if track.source is Some(s) {
    s.rate
  } else if track.live is Some(live) {
    live.playback_rate()
  } else {
    48000
  }
  self.app_input = track.source is Some({ input: App(_), .. })
  let frames = if track.source is Some(s) { s.frames } else { 0L }
  let t = Timeline::new(self.rate, frames)
  t.generation = self.timeline.generation + 1
  self.timeline = t
}

///|
/// A pending host read can outlive the control request. Retire its task before
/// closing a descriptor or deleting temporary decoded media.
fn Room::retire(self : Room, group : @async.TaskGroup[Unit]) -> Unit {
  let track = self.track
  self.clear_preview(group)
  let old = self.worker
  if old is Some(worker) {
    worker.cancel()
  }
  group.spawn_bg(() => {
    defer track.dispose()
    if old is Some(worker) {
      worker.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        e => raise e
      }
    }
  })
}

///|
fn Multiroom::replace_track(
  self : Multiroom,
  live : Room,
  draft : Room,
  group : @async.TaskGroup[Unit],
) -> Unit {
  let old = live.timeline.state
  live.retire(group)
  live.track = draft.track
  live.playlist = draft.playlist
  live.timeline = draft.timeline
  live.rate = draft.rate
  live.app_input = draft.app_input
  live.announce_change(old)
  live.broadcast_metadata()
  self.start_room(live, group)
}

///|
fn Room::broadcast_metadata(self : Room) -> Unit {
  let now = @transport.now_us() catch { _ => self.origin }
  for _, p in self.players {
    p.send_control(self.group_message())
    self.notify_roles(p, now - self.origin)
    p.send_artwork(self.track.artwork, now - self.origin)
  }
}
