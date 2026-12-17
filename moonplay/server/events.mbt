///|
priv struct EventLog {
  entries : @queue.Queue[(Int64, Json, Int32)]
  mut size : Int32
  wake : @cond_var.Cond
  mut notify : ((Json) -> Unit)?
}

///|
fn EventLog::new() -> EventLog {
  { entries: @queue.Queue([]), size: 0, wake: @cond_var.Cond(), notify: None, }
}

///|
fn EventLog::record(
  self : EventLog,
  revision : Int64,
  action : Action,
  value : Json,
  snapshot : Json,
) -> Json {
  let (kind, id) = match action {
    Create =>
      (
        "group.created",
        if value is { "id": id, .. } {
          id
        } else {
          Json::null()
        },
      )
    DeleteGroup(id) => ("group.deleted", Json(id))
    Members(id) => ("topology.changed", Json(id))
    Update(id) => ("group.updated", Json(id))
    Transport(id) => ("group.updated", Json(id))
    Speaker(_) | SetRole(_) | Equalizer(_, _) =>
      ("speaker.updated", Json::null())
    Batch(id) => ("speaker.updated", Json(id))
    Pair(id, op) =>
      (if op == "set" { "topology.changed" } else { "group.updated" }, Json(id))
    Topology | Switch(_) => ("topology.changed", Json::null())
    Trust | Revoke(_) => ("security.changed", Json::null())
    Measure(id, op) => ("calibration." + op, Json(id))
    Identify(_) => ("speaker.identify", Json::null())
    Named(_, remove) =>
      (if remove { "playlist.deleted" } else { "playlist.saved" }, Json::null())
    EditQueue(id) => ("queue.updated", Json(id))
    Advance(id) | Ended(id) => ("track.ended", Json(id))
  }
  let info : Map[String, Json] = {
    "type": Json(kind),
    "revision": @core.time_number(revision),
    "snapshot": snapshot,
  }
  if id is String(_) {
    info["group_id"] = id
  }
  if action
    is (Speaker(device)
    | SetRole(device)
    | Switch(device)
    | Equalizer(device, _)
    | Identify(device)) {
    info["speaker_id"] = Json(device)
  }
  if action is Transport(_) &&
    value is { "command": "seek" | "seek_relative", .. } &&
    id is String(room) &&
    snapshot is { "groups": Object(groups), .. } &&
    groups.get(room) is Some({ "position_ms": pos, .. }) {
    info["seek_position_ms"] = pos
  }
  let data = Json::object(info)
  // Cap the serialized history by both revision count and size. The newest
  // event remains replayable even after a large library edit.
  let cost = @utf8.encode(data.stringify()).length()
  while (self.entries.length() >= 256 || self.size + cost > 8388608) &&
        self.entries.pop() is Some((_, _, old)) {
    self.size -= old
  }
  self.size += cost
  self.entries.push((revision, data, cost))
  if self.notify is Some(cb) {
    cb(data)
  }
  self.wake.broadcast()
  data
}

///|
async fn EventLog::subscribe(
  self : EventLog,
  request : @http.Request,
  peer : @transport.Peer,
  current : Int64,
) -> Unit {
  let conn = peer.http
  let mut last = if request.path == "/api/v1/events" {
    current
  } else if request.path.strip_prefix("/api/v1/events?after_revision=")
    is Some(raw) {
    @string.parse_int64(raw) catch {
      _ => return conn.send_response(400, "Bad Request")
    }
  } else {
    return conn.send_response(400, "Bad Request")
  }
  guard last >= 0L && last <= current else {
    return conn.send_response(409, "Conflict")
  }
  let ws = peer.upgrade(request)
  defer ws.close()
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true, () => {
      for ;; {
        let messages = self.entries.to_array()
        if (messages.is_empty() && last < current) ||
          (messages.get(0) is Some((oldest, _, _)) && last < oldest - 1L) {
          last = if messages.last() is Some((rev, _, _)) {
            rev
          } else {
            current
          }
          let notice : Json = {
            "type": "snapshot.required",
            "revision": @core.time_number(last),
          }
          @async.with_timeout(5000, () => ws.send_text(notice.stringify()))
          continue
        }
        let mut idle = true
        for (rev, data, _) in messages {
          if rev > last {
            idle = false
            @async.with_timeout(5000, () => ws.send_text(data.stringify()))
            last = rev
          }
        }
        if idle {
          if @async.with_timeout_opt(15000, () => self.wake.wait()) is None {
            ws.ping()
          }
        }
      }
    })
    for ;; {
      let incoming = ws.recv()
      ignore(read_bounded(incoming, 1024))
    }
  }
}
