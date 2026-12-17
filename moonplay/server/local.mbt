///|
/// In-process controller. The host owns its command queue, including thread
/// synchronization. Each request is UTF-8 JSON, optionally followed by a
/// newline and raw PCM. poll and on_event must never block the audio loop.
pub(all) struct LocalControl {
  poll : () -> Bytes?
  on_event : (Json) -> Unit
}

///|
priv struct AppLinks {
  access : Access
  greeting : @core.Message
  dialers : Map[String, @async.Task[Unit]]
}

///|
async fn Multiroom::serve_host(
  self : Multiroom,
  host : LocalControl,
  group : @async.TaskGroup[Unit],
  links : AppLinks,
) -> Unit {
  for ;; {
    for _ in 0..<8 {
      guard (host.poll)() is Some(data) else { break }
      let mut id = Json::null()
      let (status, body) = try {
        guard data.length() <= 1114112 else { fail("host packet too large") }
        let end = data.find(b"\n").unwrap_or(data.length())
        let header = @json.parse(
          @utf8.decode(data[:end]),
          reject_duplicate_keys=true,
          preserve_number_repr=true,
        )
        guard header is Object(fields) else { fail("invalid packet") }
        id = fields.get_or_default("id", Json::null())
        let bytes = if end < data.length() {
          data[end + 1:].to_owned()
        } else {
          b""
        }
        self.local_request(fields, bytes, group, links)
      } catch {
        e => {
          if @async.is_being_cancelled() {
            raise e
          }
          let (status, _, code) = command_error(e)
          (status, { "code": Json(code) })
        }
      }
      (host.on_event)({
        "type": "reply",
        "id": id,
        "status": Json(status),
        "body": body,
        "revision": @core.time_number(self.revision),
      })
    }
    @async.sleep(5)
  }
}

///|
/// Share the same revision checks, transaction log and device semantics as
/// controllers on the network. This entry point is local to the owning app.
async fn Multiroom::local_request(
  self : Multiroom,
  fields : Map[String, Json],
  bytes : Bytes,
  group : @async.TaskGroup[Unit],
  links : AppLinks,
) -> (Int32, Json) {
  guard fields.get("method") is Some(String(verb)) &&
    fields.get("path") is Some(String(path)) else {
    fail("missing method/path")
  }
  let meth : @http.RequestMethod = match verb {
    "GET" => Get
    "PATCH" => Patch
    "POST" => Post
    "DELETE" => Delete
    "PUT" => Put
    _ => fail("unknown method")
  }
  let body = fields.get_or_default("body", {})
  if meth == Post &&
    path.split("/").to_array()
    is ["", "api", "v1", "groups", key, "pcm", "push"] {
    let token = if fields.get("stream_id") is Some(String(id)) {
      Some(id)
    } else {
      None
    }
    return self.accept_live(@percent.decode(key), token, bytes)
  }
  guard bytes.is_empty() else { fail("unexpected binary body") }
  if meth == Post && path == "/api/v1/network/changed" {
    return (200, { "reconnecting": Json(self.reconnect()) })
  }
  // Dial destinations are privileged host configuration. Never expose the
  // token, the address or the ability to open a connection to a web client.
  if meth == Post && path == "/api/v1/speakers/connect" {
    guard body is Object(options) &&
      options.get("client_id") is Some(String(key)) &&
      options.get("host") is Some(String(host)) &&
      options.get("port") is Some(port) else {
      fail("missing address")
    }
    let token = match options.get("token") {
      Some(String(value)) => Some(value)
      None | Some(Null) => None
      _ => fail("invalid device token")
    }
    let dest : SpeakerTarget = {
      client_id: key,
      host,
      port: @json.from_json(port),
      token,
    }
    dest.check()
    if links.dialers.get(key) is Some(old) {
      old.cancel()
    } else if links.dialers.length() >= 256 {
      return (409, { "code": "connection_limit" })
    }
    links.dialers[key] = group.spawn(no_wait=true, () => {
      self.dial(dest, links.greeting, group)
    })
    return (202, { "speaker_id": Json(key) })
  }
  if meth == Delete &&
    path.split("/").to_array()
    is ["", "api", "v1", "speakers", raw, "connection"] {
    let key = validated_id(@percent.decode(raw))
    guard links.dialers.get(key) is Some(task) else {
      return (404, { "code": "not_connected" })
    }
    links.dialers.remove(key)
    task.cancel()
    return (204, Json::null())
  }
  if meth == Post &&
    path is ("/api/v1/library/refresh" | "/api/v1/library/loudness/scan") {
    guard body is Object(_) else { fail("invalid options") }
    return self.library_job(path == "/api/v1/library/refresh", group)
  }
  if meth == Get {
    return match path {
      "/api/v1/security" => (200, self.security(links.access))
      "/api/v1/snapshot" =>
        (200, self.snapshot(@transport.now_us() - self.origin))
      "/api/v1/diagnostics" => (200, self.diagnostics())
      "/api/v1/playlists" => (200, self.public_playlists())
      "/api/v1/library/loudness/status" => {
        if !self.media.catalog.scanning {
          self.media.ensure_library()
        }
        (200, self.media.catalog.status())
      }
      _ if path == "/api/v1/library/tracks" ||
        path.has_prefix("/api/v1/library/tracks?") => {
        self.media.ensure_library()
        let (_, query) = path.split_once("?").unwrap_or((path[:], ""))
        (200, self.media.catalog.list(query))
      }
      _ if path.split("/").to_array()
        is ["", "api", "v1", "speakers", id, "room-eq"] => {
        let key = validated_id(@percent.decode(id))
        (200, { "speaker_id": Json(key), "room_eq": self.eq_for(key) })
      }
      _ => (404, { "code": "not_found" })
    }
  }
  let request : @http.Request = { meth, path, headers: Map([]), }
  guard route(request) is Some(action) else {
    return (404, { "code": "not_found" })
  }
  let expected = if fields.get("revision") is Some(raw) {
    let event : @core.Message = { kind: "revision", payload: { "n": raw }, }
    Some(event.time("n"))
  } else {
    None
  }
  let key = if fields.get("idempotency_key") is Some(String(key)) {
    Some(key)
  } else {
    None
  }
  let before = self.revision
  let (revision, response) = self.change(action, body, expected, group, key?)
  let code = if action is Revoke(_) {
    204
  } else if action is (Create | Trust) && revision > before {
    201
  } else {
    200
  }
  (code, response)
}
