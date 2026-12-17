///|
/// Canonical order is stable even when the transport uses a shuffled order.
#derive(ToJson, FromJson)
priv struct Playlist {
  tracks : Array[Json]
  current_index : Int32
  repeat : String
  shuffle : Bool
  order : Array[Int32]
}

///|
fn Playlist::ordered(self : Playlist, shuffle : Bool) -> Playlist {
  let indices = Array::makei(self.tracks.length(), i => i)
  if shuffle {
    indices.swap(0, self.current_index)
    for i in 1..<indices.length() {
      indices.swap(i, i + @random.int32(limit=indices.length() - i))
    }
  }
  { ..self, shuffle, order: indices, }
}

///|
fn Playlist::parse(value : Json) -> Playlist raise {
  guard value is Object(fields) &&
    fields.get("tracks") is Some(Array(tracks)) &&
    !tracks.is_empty() &&
    tracks.length() <= 512 else {
    fail("expected 1-512 tracks")
  }
  let current_index : Int32 = @json.from_json(
    fields.get_or_default("current_index", 0),
  )
  let mode : String = @json.from_json(fields.get_or_default("repeat", "off"))
  let shuffle : Bool = @json.from_json(fields.get_or_default("shuffle", false))
  guard current_index >= 0 &&
    current_index < tracks.length() &&
    mode is ("off" | "one" | "all") else {
    fail("invalid playlist options")
  }
  let list : Playlist = {
    tracks,
    current_index,
    repeat: mode,
    shuffle,
    order: [],
  }
  list.ordered(shuffle)
}

///|
fn Playlist::validate(self : Playlist) -> Unit raise {
  guard self.order.length() == self.tracks.length() &&
    !self.tracks.is_empty() &&
    self.tracks.length() <= 512 &&
    self.repeat is ("off" | "one" | "all") &&
    self.current_index >= 0 &&
    self.current_index < self.tracks.length() else {
    fail("invalid list")
  }
  let seen = Array::make(self.order.length(), false)
  for i in self.order {
    guard i >= 0 && i < seen.length() && !seen[i] else {
      fail("invalid shuffle order")
    }
    seen[i] = true
  }
}

///|
fn Playlist::successor(self : Playlist, automatic : Bool) -> Int32? {
  if automatic && self.repeat == "one" {
    return Some(self.current_index)
  }
  let pos = self.order.search(self.current_index).unwrap() + 1
  if automatic && pos == self.order.length() && self.repeat == "off" {
    return None
  }
  Some(self.order[pos % self.order.length()])
}

///|
fn public_track(spec : Json) -> Json {
  guard spec is { "kind": String(kind), "uri": String(uri), .. } else {
    return Json::null()
  }
  let title = if spec is { "metadata": { "title": String(name), .. }, .. } {
    name
  } else if kind == "file" {
    @path.Path(uri).basename().to_owned()
  } else if kind == "library" {
    uri
  } else {
    kind
  }
  {
    "kind": Json(kind),
    "title": Json(title),
    "uri": Json(
      if kind == "library" {
        uri
      } else if kind == "file" {
        "local"
      } else {
        "app"
      },
    ),
  }
}

///|
fn Playlist::public_list(self : Playlist) -> Json {
  {
    "tracks": Json::array(self.tracks.map(public_track)),
    "current_index": Json(self.current_index),
    "repeat": Json(self.repeat),
    "shuffle": Json(self.shuffle),
    "shuffle_order": Json(self.order),
  }
}

///|
fn Multiroom::public_playlist_map(self : Multiroom) -> Json {
  let lists : Map[String, Json] = Map([])
  for key, list in self.playlists {
    lists[key] = list.public_list()
  }
  Json::object(lists)
}

///|
fn Multiroom::public_playlists(self : Multiroom) -> Json {
  {
    "playlists": self.public_playlist_map(),
    "revision": @core.time_number(self.revision),
  }
}

///|
async fn Multiroom::validate_list(self : Multiroom, list : Playlist) -> Unit {
  list.validate()
  for spec in list.tracks {
    guard spec is { "kind": String(kind), "uri": String(uri), .. } else {
      fail("missing source")
    }
    match kind {
      "library" => {
        self.media.ensure_library()
        guard self.media.catalog.tracks.contains(uri) else {
          fail("unknown library track")
        }
      }
      "file" if uri == "local" && self.source is Some({ input: File(_), .. }) =>
        ()
      "file" => ignore(self.media.resolve_file(uri))
      "pcm" if uri != "live" &&
        (
          self.media.clips.contains(uri) ||
          (uri == "app" && self.source is Some({ input: App(_), .. }))
        ) => ()
      "url" | "http" | "https" if self.media.origins.contains(
          network_origin(uri),
        ) => ignore(track_headers(spec))
      _ => fail("unavailable playlist track")
    }
  }
}

///|
async fn Multiroom::select_list(
  self : Multiroom,
  room : Room,
  list : Playlist,
) -> Unit {
  self.validate_list(list)
  let track = self.media.resolve(list.tracks[list.current_index], self.source)
  guard track.source is Some(_) else { fail("queue requires finite sources") }
  room.select(track)
  room.playlist = Some(list)
  room.prepare_dsp({})
}

///|
fn index_value(
  fields : Map[String, Json],
  key : String,
  n : Int32,
) -> Int32 raise {
  let i : Int32 = @json.from_json(fields.get_or_default(key, -1))
  guard i >= 0 && i < n else { fail("bad queue index") }
  i
}

///|
fn Playlist::edit(self : Playlist, value : Json) -> (Playlist?, Bool) raise {
  guard value is Object(fields) && fields.get("command") is Some(String(op)) else {
    fail("missing queue command")
  }
  let tracks = self.tracks.copy()
  let n = tracks.length()
  let mut index = self.current_index
  let mut changed = false
  match op {
    "repeat_off" | "repeat_one" | "repeat_all" =>
      return (Some({ ..self, repeat: op[7:].to_owned(), }), false)
    "shuffle" | "unshuffle" =>
      return (Some(self.ordered(op == "shuffle")), false)
    "next" =>
      return (
        Some({ ..self, current_index: self.successor(false).unwrap(), }),
        true,
      )
    "previous" => {
      let pos = self.order.search(index).unwrap()
      return (
        Some({ ..self, current_index: self.order[(pos + n - 1) % n], }),
        true,
      )
    }
    "clear" => return (None, true)
    "append" | "play_next" => {
      guard fields.get("tracks") is Some(Array(more)) &&
        !more.is_empty() &&
        n + more.length() <= 512 else {
        fail("empty or oversized queue")
      }
      let at = if op == "append" { n } else { index + 1 }
      for i, s in more {
        tracks.insert(at + i, s)
      }
    }
    "move" => {
      let from = index_value(fields, "from_index", n)
      let dest = index_value(fields, "to_index", n)
      let track = tracks.remove(from)
      tracks.insert(dest, track)
      if from == index {
        index = dest
      } else if from < index && dest >= index {
        index -= 1
      } else if from > index && dest <= index {
        index += 1
      }
    }
    "remove" => {
      let i = index_value(fields, "index", n)
      if n == 1 {
        return (None, true)
      }
      ignore(tracks.remove(i))
      if i < index {
        index -= 1
      } else if i == index {
        index = index.min(n - 2)
        changed = true
      }
    }
    "play_index" =>
      return (
        Some({ ..self, current_index: index_value(fields, "index", n), }),
        true,
      )
    _ => fail("unknown queue command")
  }
  let list = { ..self, tracks, current_index: index, }
  let updated = list.ordered(self.shuffle)
  if op == "play_next" && self.shuffle {
    let extra = tracks.length() - n
    let order = updated.order.filter(i => i <= index || i > index + extra)
    for i in 1..<=extra {
      order.insert(i, index + i)
    }
    return (Some({ ..updated, order, }), changed)
  }
  (Some(updated), changed)
}

///|
async fn Multiroom::edit_queue(
  self : Multiroom,
  next : Multiroom,
  id : String,
  value : Json,
  group : @async.TaskGroup[Unit],
) -> (Int64) -> Unit {
  let live = self.lookup(id)
  let room = next.lookup(id)
  let spec = live.track.reference()
  let (list, changed) = if room.playlist is Some(prev) {
    prev.edit(value)
  } else if value
    is { "command": "append" | "play_next", "tracks": Array(more), .. } &&
    spec is None {
    (Some(Playlist::parse({ "tracks": Json::array(more) })), true)
  } else if value is { "command": "clear", .. } {
    (None, true)
  } else {
    guard spec is Some(first) else { fail("no queue") }
    let single = Playlist::parse({ "tracks": [first] })
    single.edit(value)
  }
  room.playlist = list
  if list is Some(selected) {
    if changed {
      next.select_list(room, selected)
    } else {
      next.validate_list(selected)
    }
  } else {
    room.select(Track::silence())
    room.timeline.state = Stopped
    room.prepare_dsp({})
  }
  _ => {
    if changed {
      live.adopt_dsp(room, false)
      self.replace_track(live, room, group)
    } else {
      live.clear_preview(group)
      live.playlist = list
      live.broadcast_metadata()
    }
  }
}

///|
fn Track::reference(self : Track) -> Json? {
  guard self.source is Some(s) else { return None }
  if self.spec is Some(raw) {
    return Some(raw)
  }
  if s.input is App(_) {
    return Some({ "kind": "pcm", "uri": "app" })
  }
  Some({ "kind": "file", "uri": "local" })
}
