///|
/// A catalog owns paths. Its public API exposes stable IDs and relative names
/// only. Neither cached records nor controller-supplied IDs are file paths.
priv struct Catalog {
  index : String?
  lock : @async.Mutex
  mut loaded : Bool
  mut scanning : Bool
  mut running : Bool
  mut failed : Int32
  mut skipped : Int32
  mut tracks : Map[String, Song]
  mut files : Map[String, Song]
}

///|
fn Catalog::new(index : String?) -> Catalog {
  {
    index,
    lock: @async.Mutex(),
    loaded: false,
    scanning: false,
    running: false,
    failed: 0,
    skipped: 0,
    tracks: Map([]),
    files: Map([]),
  }
}

///|
#derive(ToJson, FromJson)
priv struct Entry {
  stamp : String
  hash : String
  tags : Json
  mut loudness : @dsp.Loudness?
}

///|
priv struct Song {
  id : String
  file : String
  relative : String
  entry : Entry
  has_picture : Bool
  duplicate : String?
}

///|
fn Song::metadata(self : Song) -> Json {
  let md = if self.entry.tags is Object(data) { data.copy() } else { Map([]) }
  md["track_id"] = Json(self.id)
  if self.has_picture {
    md["artwork_url"] = Json("/api/v1/library/tracks/" + self.id + "/artwork")
  }
  if self.entry.loudness is Some(v) {
    md["integrated_lufs"] = Json(v.integrated_lufs)
    md["true_peak_db"] = Json(v.true_peak_db)
    if !md.contains("replay_gain_db") {
      md["replay_gain_db"] = Json(v.gain_db)
    }
  }
  Json::object(md)
}

///|
fn Song::summary(self : Song) -> Json {
  guard self.metadata() is Object(md) else { return Json::null() }
  md["id"] = Json(self.id)
  md["uri"] = Json(self.id)
  md["relative_path"] = Json(self.relative)
  md["content_hash"] = Json(self.entry.hash)
  md["source"] = { "kind": "library", "uri": Json(self.id) }
  if self.duplicate is Some(duplicate) {
    md["duplicate_of"] = Json(duplicate)
  }
  Json::object(md)
}

///|
async fn Media::read_tags(
  self : Media,
  file : String,
  network~ : Bool = false,
) -> Json {
  let name = @path.Path(file).basename().to_owned()
  let md : Map[String, Json] = {
    "title": Json(if network { "Network audio" } else { name }),
  }
  if self.probe is Some(probe) {
    let raw = probe(file) catch {
      e => {
        if @async.is_being_cancelled() {
          raise e
        }
        Json::null()
      }
    }
    if raw is Object(values) {
      for k, v in values {
        match (k, v) {
          ("title" | "artist" | "album", String(text)) if !text
            .trim()
            .is_empty() &&
            text.length() <= 1024 => md[k] = v
          ("year" | "track_number" | "duration_ms", Number(n, ..)) if n >= 0.0 =>
            md[k] = v
          ("replay_gain_db", Number(n, ..)) if n >= -60.0 && n <= 30.0 =>
            md[k] = v
          ("embedded_artwork", True) => md[k] = v
          ("color", Object(_)) => md[k] = v
          _ => ()
        }
      }
    }
  }
  if !md.contains("duration_ms") {
    let src = Source::open(file) catch {
      e => {
        if @async.is_being_cancelled() {
          raise e
        }
        return Json::object(md)
      }
    }
    defer src.close()
    md["duration_ms"] = @core.time_number(
      src.frames * 1000L / src.rate.to_int64(),
    )
  }
  Json::object(md)
}

///|
async fn content_hash(path : String) -> String {
  let input = @fs.open(path, mode=ReadOnly)
  defer input.close()
  let digest = @crypto.SHA256::new()
  let mut chunks = 0
  while input.read_some(max_len=65536) is Some(block) {
    digest.update(block)
    chunks += 1
    if chunks % 16 == 0 {
      @async.sleep(1)
    }
  }
  @hex.encode(Bytes::from_array(digest.finalize()))
}

///|
async fn Catalog::cache(self : Catalog) -> Map[String, Entry] {
  if self.loaded {
    return self.tracks.map((_, song) => song.entry)
  }
  guard self.index is Some(path) && @fs.exists(path) else { return Map([]) }
  let file = @fs.open(path, mode=ReadOnly)
  defer file.close()
  let value = @json.parse(@utf8.decode(read_bounded(file, 33554432)))
  guard value is { "format": "moonplay-library-v1", "entries": entries, .. } else {
    return Map([])
  }
  @json.from_json(entries)
}

///|
async fn Catalog::save(self : Catalog) -> Unit {
  guard self.index is Some(path) else { return }
  let entries = self.tracks.map((_, song) => song.entry)
  let data : Json = {
    "format": "moonplay-library-v1",
    "entries": Json(entries),
  }
  let bytes = @utf8.encode(data.stringify())
  guard bytes.length() <= 33554432 else { fail("index exceeds 32 MiB") }
  let tmp = "\{path}.\{@transport.now_us()}.tmp"
  let out = @fs.create(tmp, allow_existing=false, permission=0o600)
  errdefer @fs.remove(tmp, allow_missing=true)
  {
    defer out.close()
    out.write(bytes)
    out.sync()
  }
  @fs.rename(tmp, path, replace=true)
}

///|
/// Only descend through regular directory entries. Check the canonical path
/// again at use time, even for cache hits and after removable storage changes.
async fn Media::collect(
  self : Media,
  dir : String,
  paths : Array[String],
  depth : Int32,
) -> Unit {
  guard depth <= 32 else { return }
  for name in @fs.readdir(dir, include_hidden=false, sort=true) {
    let path = dir + "/" + name
    let kind = @fs.kind(path, follow_symlink=false) catch {
      e => {
        if @async.is_being_cancelled() {
          raise e
        }
        continue
      }
    }
    match kind {
      Directory =>
        self.collect(path, paths, depth + 1) catch {
          e => {
            if @async.is_being_cancelled() {
              raise e
            }
            self.catalog.skipped += 1
          }
        }
      Regular =>
        if @path.Path(name).extname().to_lower()
          is (".wav"
          | ".wave"
          | ".flac"
          | ".mp3"
          | ".mp4"
          | ".m4a"
          | ".aac"
          | ".alac"
          | ".ogg"
          | ".oga"
          | ".opus"
          | ".aif"
          | ".aiff"
          | ".aifc"
          | ".ape"
          | ".dsf"
          | ".dff"
          | ".wma"
          | ".mka"
          | ".webm") {
          paths.push(path)
        }
      _ => ()
    }
  }
}

///|
async fn Media::index_file(
  self : Media,
  path : String,
  root : String,
  cache : Map[String, Entry],
  duplicates : Map[String, String],
) -> (Song, Bool) {
  let file = self.resolve_file(path)
  let relative = @path.Path(file).relative(base=@path.Path(root)).to_string()
  let key = @hex.encode(
    Bytes::from_array(@crypto.sha256(@utf8.encode(relative))),
  )
  let id = key[:32].to_owned()
  let (secs, nanos) = @fs.mtime(file)
  let stamp = "\{secs}.\{nanos}.\{@fs.file_size(file)}.\{@core.device_hash(root)}"
  let (entry, reused) = if cache.get(id) is Some(hit) && hit.stamp == stamp {
    (hit, true)
  } else {
    let tags = self.read_tags(file)
    guard tags is { "duration_ms": Number(n, ..), .. } && n > 0.0 else {
      fail("not a supported track")
    }
    ({ stamp, hash: content_hash(file), tags, loudness: None, }, false)
  }
  let duplicate = duplicates.get(entry.hash)
  if duplicate is None {
    duplicates[entry.hash] = id
  }
  let has_picture = entry.tags is { "embedded_artwork": true, .. } ||
    self.sidecar(file) is Some(_)
  ({ id, file, relative, entry, has_picture, duplicate, }, reused)
}

///|
async fn Media::ensure_library(self : Media) -> Unit {
  if !self.catalog.loaded {
    ignore(self.refresh(force=false))
  }
}

///|
async fn Media::refresh(self : Media, force~ : Bool = true) -> Json {
  let c = self.catalog
  c.lock.acquire()
  defer c.lock.release()
  if !force && c.loaded {
    return {}
  }
  guard !c.running else { raise LibraryBusy }
  c.scanning = true
  defer {
    c.scanning = false
  }
  c.skipped = 0
  let cache = c.cache() catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      Map([])
    }
  }
  let tracks : Map[String, Song] = Map([])
  let files : Map[String, Song] = Map([])
  let mut reused = 0
  if self.root is Some(root) {
    let paths = []
    let duplicates = Map([])
    self.collect(root, paths, 0)
    for path in paths {
      let (song, hit) = self.index_file(path, root, cache, duplicates) catch {
        e => {
          if @async.is_being_cancelled() {
            raise e
          }
          c.skipped += 1
          continue
        }
      }
      if hit {
        reused += 1
      }
      tracks[song.id] = song
      files[song.file] = song
    }
  }
  let removed = cache.keys().filter(k => !tracks.contains(k)).count()
  c.tracks = tracks
  c.files = files
  c.loaded = true
  c.save()
  {
    "total": Json(tracks.length()),
    "indexed": Json(tracks.length() - reused),
    "reused": Json(reused),
    "removed": Json(removed),
    "skipped": Json(c.skipped),
  }
}
