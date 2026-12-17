///|
fn library_query(raw : StringView) -> Map[String, String] raise {
  let params : Map[String, String] = Map([])
  if raw.is_empty() {
    return params
  }
  for item in raw.split("&") {
    guard item.split_once("=") is Some((k, v)) && !k.is_empty() else {
      fail("invalid search")
    }
    let key = @percent.decode(k)
    guard !params.contains(key) else { fail("duplicate search parameter") }
    params[key] = @percent.decode(v.replace_all(old="+", new=" "))
      .trim()
      .to_lower()
      .to_owned()
  }
  params
}

///|
fn Catalog::list(self : Catalog, raw : StringView) -> Json raise {
  let params = library_query(raw)
  let query = params.get_or_default("query", params.get_or_default("q", ""))
  let artist = params.get_or_default("artist", "")
  let album = params.get_or_default("album", "")
  let offset = @string.parse_int(params.get_or_default("offset", "0"))
  let size = @string.parse_int(params.get_or_default("limit", "0"))
  guard offset >= 0 && size >= 0 else { fail("invalid page") }
  let limit = if size == 0 { 100 } else { size.min(500) }
  let tracks = []
  let artists = Map([])
  let albums = Map([])
  let mut total = 0
  for _, song in self.tracks {
    guard song.entry.tags is Object(tags) else { continue }
    fn field(key : String) -> String {
      match tags.get(key) {
        Some(String(value)) => value
        Some(Number(n, ..)) => n.to_int().to_string()
        _ => ""
      }
    }
    let singer = field("artist")
    let record = field("album")
    if !query.is_empty() &&
      ![field("title"), singer, record, song.relative, field("year")].any(v => {
        v.to_lower().contains(query)
      }) {
      continue
    }
    if !singer.is_empty() {
      artists[singer] = true
    }
    if !artist.is_empty() && singer.to_lower() != artist {
      continue
    }
    if !record.is_empty() {
      albums[record] = true
    }
    if !album.is_empty() && record.to_lower() != album {
      continue
    }
    if total >= offset && tracks.length() < limit {
      tracks.push(song.summary())
    }
    total += 1
  }
  {
    "tracks": Json::array(tracks),
    "total": Json(total),
    "offset": Json(offset),
    "limit": Json(limit),
    "artists": Json(ordered_ids(artists)),
    "albums": Json(ordered_ids(albums)),
    "skipped": Json(self.skipped),
  }
}

///|
fn Catalog::status(self : Catalog) -> Json {
  let scanned = self.tracks
    .values()
    .filter(t => t.entry.loudness is Some(_))
    .count()
  let total = self.tracks.length()
  {
    "scanned": Json(scanned),
    "total": Json(total),
    "pending": Json(total - scanned),
    "running": Json(self.running),
    "refreshing": Json(self.scanning),
    "failed": Json(self.failed),
  }
}

///|
async fn Media::measure(self : Media, song : Song) -> @dsp.Loudness {
  let track = self.load_file(song.file, for_meter=true)
  defer track.dispose()
  guard track.source is Some(s) else { fail("expected a finite source") }
  let meter = @dsp.Meter::new(s.rate)
  let read = (s.reader)()
  let step = (s.rate / 50).to_int64()
  for start = 0L; start < s.frames; start = start + step {
    let pcm = read(start)
    meter.push(pcm[:(s.frames - start).min(step).to_int() * 2])
    if start % (step * 5L) == 0L {
      @async.sleep(1)
    }
  }
  meter.finish()
}

///|
/// Reuse an analysis for byte-identical tracks. A bad item is isolated from
/// the rest of the scan. Host cancellation still propagates through readers.
async fn Multiroom::scan_loudness(self : Multiroom) -> Unit {
  let c = self.media.catalog
  defer {
    c.running = false
  }
  let measured : Map[String, @dsp.Loudness] = Map([])
  for _, song in c.tracks {
    if song.entry.loudness is Some(result) {
      measured[song.entry.hash] = result
    }
  }
  for _, song in c.tracks {
    if song.entry.loudness is Some(_) {
      continue
    }
    let value = match measured.get(song.entry.hash) {
      Some(hit) => hit
      None =>
        self.media.measure(song) catch {
          e => {
            if @async.is_being_cancelled() {
              raise e
            }
            c.failed += 1
            continue
          }
        }
    }
    measured[song.entry.hash] = value
    song.entry.loudness = Some(value)
    for _, room in self.rooms {
      if room.track.location == Some(song.file) {
        let md = if song.metadata() is Object(data) { data } else { Map([]) }
        if room.track.metadata is Object(old) {
          for k, v in old {
            if !md.contains(k) || k is ("title" | "artist" | "album") {
              md[k] = v
            }
          }
        }
        room.track = { ..room.track, metadata: Json::object(md), }
        room.broadcast_metadata()
      }
    }
  }
  c.save() catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      c.failed += 1
    }
  }
}

///|
async fn Multiroom::library_job(
  self : Multiroom,
  refresh : Bool,
  group : @async.TaskGroup[Unit],
) -> (Int32, Json) {
  let c = self.media.catalog
  if c.running || c.scanning {
    return (409, { "code": "library_busy" })
  }
  try {
    if refresh {
      return (200, self.media.refresh())
    }
    self.media.ensure_library()
  } catch {
    LibraryBusy => return (409, { "code": "library_busy" })
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      return (503, { "code": "library_unavailable" })
    }
  }
  if c.running || c.scanning {
    return (409, { "code": "library_busy" })
  }
  c.running = true
  c.failed = 0
  group.spawn_bg(no_wait=true, () => self.scan_loudness())
  (202, c.status())
}

///|
async fn Multiroom::library(
  self : Multiroom,
  request : @http.Request,
  body : &@io.Reader,
  conn : @http.ServerConnection,
  group : @async.TaskGroup[Unit],
) -> Unit {
  let path = request.path.strip_prefix("/api/v1/library/").unwrap()
  let (resource, query) = path.split_once("?").unwrap_or((path, ""))
  let c = self.media.catalog
  if request.meth == Post {
    if resource != "refresh" && resource != "loudness/scan" {
      return conn.send_response(404, "Not Found")
    }
    if c.running || c.scanning {
      return reply_json(conn, 409, "Conflict", { "code": "library_busy" })
    }
    @async.with_timeout(4000, () => {
      let bytes = read_bounded(body, 4096)
      if bytes.length() > 0 {
        guard @json.parse(@utf8.decode(bytes)) is Object(_) else {
          fail("invalid options")
        }
      }
    }) catch {
      e => {
        if @async.is_being_cancelled() {
          raise e
        }
        return conn.send_response(400, "Bad Request")
      }
    }
    let (status, data) = self.library_job(resource == "refresh", group)
    let reason = match status {
      200 => "OK"
      202 => "Accepted"
      409 => "Conflict"
      _ => "Service Unavailable"
    }
    return reply_json(conn, status, reason, data)
  } else if request.meth != Get {
    return conn.send_response(405, "Method Not Allowed")
  }
  if resource == "loudness/status" && c.scanning {
    return reply_json(conn, 200, "OK", c.status())
  }
  self.media.ensure_library() catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      return reply_json(conn, 503, "Service Unavailable", {
        "code": "library_unavailable",
      })
    }
  }
  match (request.meth, resource.split("/").to_array()) {
    (Get, ["tracks"]) => {
      let listing = c.list(query) catch {
        _ =>
          return reply_json(conn, 400, "Bad Request", {
            "code": "invalid_query",
          })
      }
      reply_json(conn, 200, "OK", listing)
    }
    (Get, ["tracks", raw, "artwork"]) => {
      guard c.tracks.get(raw.to_owned()) is Some(song) else {
        return conn.send_response(404, "Not Found")
      }
      let file = self.media.resolve_file(song.file) catch {
        e => {
          if @async.is_being_cancelled() {
            raise e
          }
          return conn.send_response(404, "Not Found")
        }
      }
      reply_artwork(conn, self.media.cover(file, song.entry.tags, sidecar=true))
    }
    (Get, ["loudness", "status"]) => reply_json(conn, 200, "OK", c.status())
    _ => conn.send_response(404, "Not Found")
  }
}
