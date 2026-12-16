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
      opus_active: false,
    }
  }
  {
    ..self,
    rooms,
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
  let source = if room.timeline.frames == 0L { None } else { self.source }
  group.spawn_bg(() => room.stream(source))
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
fn Multiroom::prepare(
  self : Multiroom,
  next : Multiroom,
  action : Action,
  value : Json,
  now : Int64,
  group : @async.TaskGroup[Unit],
) -> ((Int64) -> Unit) raise {
  guard value is Object(fields) else { fail("expected object") }
  match action {
    Create => {
      let room = next.create_group(fields, now)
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
        guard key is ("name" | "playback_state" | "preserve_volume_offsets") else {
          fail("unsupported group field")
        }
      }
      let live = self.lookup(id)
      let room = next.lookup(id)
      update_group(room, fields, now)
      let changed = room.timeline.generation != live.timeline.generation
      _ => {
        let renamed = live.name != room.name
        live.name = room.name
        live.preserve_offsets = room.preserve_offsets
        if changed {
          live.commit_playback(room.timeline)
        } else if renamed {
          for _, p in live.players {
            p.send_control(live.group_message())
          }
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
        self.rooms.remove(id)
      }
    }
    Transport(id) => {
      let live = self.lookup(id)
      let room = next.lookup(id)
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
          let changed = room.timeline.apply(command, now)
          _ => if changed { live.commit_playback(room.timeline) }
        }
      }
    }
    Speaker(_) => fail("expected group operation")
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
) -> (Int64, Json) {
  self.writes.acquire()
  defer self.writes.release()
  if expected is Some(n) && n != self.revision {
    raise StaleRevision
  }
  guard self.revision < 9223372036854775806L else { fail("revision exhausted") }
  let now = @transport.now_us() - self.origin
  let next = self.draft()
  let commit = self.prepare(next, action, value, now, group)
  if self.store is Some(store) {
    @async.protect_from_cancel(() => store.save(next, now)) catch {
      _ => raise SaveFailed
    }
  }
  let sent = @transport.now_us() catch { _ => self.origin + now }
  commit(sent)
  self.revision = next.revision
  let revision = self.revision
  let result : Map[String, Json] = if action is Transport(id) &&
    self.lookup(id).group_snapshot(now) is Object(items) {
    items
  } else {
    Map([])
  }
  result["revision"] = @core.time_number(revision)
  result["snapshot"] = self.snapshot(now)
  (revision, Json::object(result))
}
