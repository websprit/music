///|
/// A draft has no connections, codec state or background tasks. Validation
/// and edits cannot enqueue commands, change live levels or flush audio.
/// Both persistent and in-memory servers use this exact command path.
fn Multiroom::draft(self : Multiroom) -> Multiroom {
  let rooms : Map[String, Room] = Map([])
  for id, room in self.rooms {
    rooms[id] = {
      ..room,
      configured: room.configured.copy(),
      players: Map([]),
      timeline: { ..room.timeline, state: room.timeline.state, },
      lanes: Map([]),
      encoder: None,
      worker: None,
      opus_active: false,
    }
  }
  {
    ..self,
    rooms,
    settings: self.settings.copy(),
    trusted: self.trusted.copy(),
    equalizers: self.equalizers.copy(),
    playlists: self.playlists.copy(),
    media: { ..self.media, pending: [], },
    default_room: rooms.get("default").unwrap(),
    revision: self.revision + 1L,
  }
}

///|
fn Multiroom::start_room(
  self : Multiroom,
  room : Room,
  group : @async.TaskGroup[Unit],
) -> Unit {
  room.worker = Some(group.spawn(() => room.stream(self, group)))
}

///|
fn Room::commit_playback(self : Room, next : Timeline) -> Unit {
  let old = self.timeline.state
  self.timeline.state = next.state
  self.timeline.restart(next.first_frame)
  self.announce_change(old)
}

///|
/// Resolve the action exactly once. The returned operation runs synchronously
/// after atomic replacement and uses the players connected at commit time.
async fn Multiroom::prepare(
  self : Multiroom,
  next : Multiroom,
  action : Action,
  value : Json,
  now : Int64,
  group : @async.TaskGroup[Unit],
) -> (Int64) -> Unit {
  guard value is Object(fields) else { fail("expected object") }
  match action {
    Create => {
      let basic = fields.copy()
      basic.remove("source")
      basic.remove("metadata")
      basic.remove("progress")
      basic.remove("artwork_base64")
      basic.remove("dsp")
      basic.remove("playlist")
      if fields.contains("source") || fields.contains("playlist") {
        basic.remove("playback_state")
      }
      let room = next.create_group(basic, now)
      next.configure_track(room, fields)
      update_group(room, fields, now)
      room.prepare_dsp(fields)
      sent => {
        let ids = room.configured.copy()
        room.configured.clear()
        self.rooms[room.id] = room
        self.replace_members(room, ids, sent)
        self.start_room(room, group)
      }
    }
    Members(id) => {
      guard fields.length() == 1 && fields.get("members") is Some(members) else {
        fail("expected members")
      }
      let live = self.lookup(id)
      let ids = validate_members(members)
      next.replace_members(next.lookup(id), ids, self.origin + now)
      sent => self.replace_members(live, ids, sent)
    }
    Update(id) => {
      for key, _ in fields {
        guard key
          is ("name"
          | "playback_state"
          | "preserve_volume_offsets"
          | "source"
          | "metadata"
          | "progress"
          | "artwork_base64"
          | "dsp"
          | "playlist") else {
          fail("unsupported group field")
        }
      }
      let live = self.lookup(id)
      let room = next.lookup(id)
      next.configure_track(room, fields)
      update_group(room, fields, now)
      room.prepare_dsp(fields)
      let changed = room.timeline.generation != live.timeline.generation
      _ => {
        let renamed = live.name != room.name
        live.name = room.name
        live.preserve_offsets = room.preserve_offsets
        let replacing = fields.contains("source") || fields.contains("playlist")
        if fields.contains("dsp") || replacing {
          live.adopt_dsp(room, fields.contains("dsp") && !replacing)
        }
        if replacing {
          self.replace_track(live, room, group)
        } else if changed {
          live.commit_playback(room.timeline)
        } else if renamed {
          for _, p in live.players {
            p.send_control(live.group_message())
          }
        }
        if !replacing &&
          (
            fields.contains("metadata") ||
            fields.contains("progress") ||
            fields.contains("artwork_base64")
          ) {
          live.track = room.track
          live.broadcast_metadata()
        }
      }
    }
    DeleteGroup(id) => {
      let room = self.lookup(id)
      guard id != "default" &&
        room.players.is_empty() &&
        room.configured.is_empty() else {
        fail("cannot remove default or occupied group")
      }
      next.rooms.remove(id)
      _ => {
        room.removed = true
        room.retire(group)
        self.rooms.remove(id)
      }
    }
    Transport(id) | Ended(id) => {
      let live = self.lookup(id)
      let room = next.lookup(id)
      if value is { "command": String(cmd), .. } &&
        cmd
        is ("next"
        | "previous"
        | "repeat_one"
        | "repeat_off"
        | "repeat_all"
        | "shuffle"
        | "unshuffle") {
        return self.edit_queue(next, id, value, group)
      }
      if value is { "command": String(op), "stream_id": String(token), .. } &&
        op is ("flush" | "end") {
        guard live.track.live is Some(input) &&
          input.serial == token &&
          !input.finished else {
          raise StaleStream
        }
        if op == "flush" {
          room.timeline.restart(0L)
          return _ => {
            input.flush()
            input.last = @transport.now_us() catch { _ => input.last }
            live.track = { ..live.track, progress: None, }
            live.commit_playback(room.timeline)
          }
        }
        return _ => input.finished = true
      }
      match live.resolve(value) {
        Volume(volume) => {
          room.group_volume = Some(volume)
          sent => live.set_volume(volume, sent)
        }
        Mute(mute) => {
          room.group_mute = Some(mute)
          sent => live.set_mute(mute, sent)
        }
        Playback(command) => {
          if room.track.empty && command is (Play | Pause) {
            fail("no audio selected")
          }
          let changed = room.timeline.apply(command, now)
          _ => if changed { live.commit_playback(room.timeline) }
        }
      }
    }
    Speaker(id) =>
      self.prepare_device(
        next,
        validated_id(id),
        @core.PlayerCommand::decode(value),
      )
    Named(raw, remove) => {
      let name = validated_id(raw)
      if remove {
        guard next.playlists.contains(name) else { fail("no such playlist") }
        next.playlists.remove(name)
      } else {
        let list = if value is { "source_group": String(room), .. } {
          guard self.lookup(room).playlist is Some(active) else {
            fail("empty queue")
          }
          active
        } else {
          Playlist::parse(value)
        }
        next.validate_list(list)
        next.playlists[name] = list
      }
      _ => ()
    }
    EditQueue(id) => self.edit_queue(next, id, value, group)
    Advance(id) => self.prepare_advance(next, id, value, group)
    Equalizer(id, clear) =>
      self.prepare_eq(next, validated_id(id), value, clear)
    Measure(id, op) => self.prepare_calibration(next, id, op, value, group)
    Identify(id) => {
      let room = self.room_for(id)
      guard room.players.get(id) is Some(p) &&
        !p.closed &&
        p.audio() &&
        p.available else {
        raise Offline
      }
      if room.measuring {
        raise BusyRoom
      }
      _ => room.begin_probe([id], group)
    }
    _ => self.prepare_topology(next, action, value, now)
  }
}

///|
priv struct Receipt {
  action : Action
  digest : Bytes
  revision : Int64
  result : Json
  cost : Int32
}

///|
/// Keep key comparisons independent of JSON field order without retaining
/// uploaded recordings, cover images or authorization headers in the cache.
fn receipt_body(value : Json) -> Json {
  match value {
    Object(fields) => {
      let result : Map[String, Json] = Map([])
      for k in ordered_ids(fields) {
        result[k] = receipt_body(fields.get(k).unwrap())
      }
      Json::object(result)
    }
    Array(values) => Json::array(values.map(receipt_body))
    _ => value
  }
}

///|
/// Serialize writers only after the entire HTTP body has been read. Snapshots,
/// clock samples and audio sessions can keep using the committed rooms while
/// asynchronous file operations are in progress.
async fn Multiroom::change(
  self : Multiroom,
  action : Action,
  value : Json,
  expected : Int64?,
  group : @async.TaskGroup[Unit],
  key? : String,
) -> (Int64, Json) {
  self.writes.acquire()
  defer self.writes.release()
  let fingerprint = if key is Some(k) {
    guard !k.trim().is_empty() && @utf8.encode(k).length() <= 256 else {
      fail("invalid idempotency key")
    }
    let digest = Bytes::from_array(
      @crypto.sha256(@utf8.encode(receipt_body(value).stringify())),
    )
    if self.receipts.get(k) is Some(r) {
      guard r.action == action && r.digest == digest else { raise KeyConflict }
      return (r.revision, r.result)
    }
    digest
  } else {
    b""
  }
  if expected is Some(n) && n != self.revision {
    raise StaleRevision
  }
  guard self.revision < 9223372036854775806L else { fail("revision exhausted") }
  let now = @transport.now_us() - self.origin
  if action
    is (Update(id) | Transport(id) | EditQueue(id) | Advance(id) | Ended(id)) &&
    self.lookup(id).measuring {
    raise BusyRoom
  }
  let next = self.draft()
  errdefer next.release_pending()
  let commit = self.prepare(next, action, value, now, group)
  let cleanup = self.cleanup_pairs(next)
  if self.store is Some(store) {
    @async.protect_from_cancel(() => store.save(next, now)) catch {
      _ => raise SaveFailed
    }
  }
  let sent = @transport.now_us() catch { _ => self.origin + now }
  self.settings = next.settings
  self.trusted = next.trusted
  self.equalizers = next.equalizers
  self.playlists = next.playlists
  commit(sent)
  cleanup(sent)
  self.revision = next.revision
  let revision = self.revision
  let snapshot = self.snapshot(sent - self.origin)
  let event = self.events.record(revision, action, value, snapshot)
  let result : Map[String, Json] = if action is Transport(id) &&
    self.lookup(id).group_snapshot(sent - self.origin, settings=self.settings)
    is Object(items) {
    items
  } else if action is Measure(id, op) &&
    self.lookup(id).calibration is Some(c) &&
    c.response(op) is Object(data) {
    data.copy()
  } else {
    Map([])
  }
  result["revision"] = @core.time_number(revision)
  result["snapshot"] = snapshot
  result["event"] = event
  if action is Equalizer(id, _) {
    result["speaker_id"] = Json(id)
    result["room_eq"] = self.eq_for(id)
  }
  if action is Speaker(id) {
    result["speaker_id"] = Json(id)
    result["command"] = value
  }
  let reply = Json::object(result)
  if key is Some(k) {
    let cost = @utf8.encode(reply.stringify()).length()
    let mut total = self.receipts
      .values()
      .fold(init=cost, (sum, r) => sum + r.cost)
    while (self.receipts.length() >= 64 || total > 8388608) &&
          self.receipts.keys().next() is Some(old) {
      total -= self.receipts.get(old).unwrap().cost
      self.receipts.remove(old)
    }
    self.receipts[k] = {
      action,
      digest: fingerprint,
      revision,
      result: reply,
      cost,
    }
  }
  (revision, reply)
}
