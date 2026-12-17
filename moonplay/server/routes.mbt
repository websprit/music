///|
#derive(Eq)
priv enum Action {
  Create
  Update(String)
  DeleteGroup(String)
  Members(String)
  Transport(String)
  Speaker(String)
  Batch(String)
  Pair(String, String)
  SetRole(String)
  Topology
  Switch(String)
  Trust
  Revoke(String)
  Equalizer(String, Bool)
  Measure(String, String)
  Identify(String)
  Named(String, Bool)
  EditQueue(String)
  Advance(String)
  Ended(String)
}

///|
fn route(request : @http.Request) -> Action? raise {
  let parts = request.path.split("/").to_array()
  match (request.meth, parts) {
    (Put | Delete, ["", "api", "v1", "playlists", name]) =>
      Some(Named(@percent.decode(name), request.meth == Delete))
    (Post, ["", "api", "v1", "groups", id, "queue"]) =>
      Some(EditQueue(@percent.decode(id)))
    (Post, ["", "api", "v1", "speakers", raw, "identify"]) =>
      Some(Identify(@percent.decode(raw)))
    (Post, ["", "api", "v1", "groups", raw, "calibration", op]) if op
      is ("start" | "analyze" | "apply") =>
      Some(Measure(@percent.decode(raw), op.to_owned()))
    (Put | Delete, ["", "api", "v1", "speakers", raw, "room-eq"]) =>
      Some(Equalizer(@percent.decode(raw), request.meth == Delete))
    (Post, ["", "api", "v1", "security", "trusted-devices"]) => Some(Trust)
    (Delete, ["", "api", "v1", "security", "trusted-devices", raw]) =>
      Some(Revoke(@percent.decode(raw)))
    (Put, ["", "api", "v1", "topology"]) => Some(Topology)
    (Post, ["", "api", "v1", "speakers", raw, "switch-group"]) =>
      Some(Switch(@percent.decode(raw)))
    (Put, ["", "api", "v1", "speakers", raw, "channel-role"]) =>
      Some(SetRole(@percent.decode(raw)))
    (Post, ["", "api", "v1", "groups", raw, "speaker-control"]) =>
      Some(Batch(@percent.decode(raw)))
    (Put, ["", "api", "v1", "groups", raw, "stereo-pair"]) =>
      Some(Pair(@percent.decode(raw), "set"))
    (Delete, ["", "api", "v1", "groups", raw, "stereo-pair"]) =>
      Some(Pair(@percent.decode(raw), "clear"))
    (Post, ["", "api", "v1", "groups", raw, "stereo-pair", "swap"]) =>
      Some(Pair(@percent.decode(raw), "swap"))
    (Post, ["", "api", "v1", "groups"]) => Some(Create)
    (Patch, ["", "api", "v1", "groups", raw]) =>
      Some(Update(@percent.decode(raw)))
    (Delete, ["", "api", "v1", "groups", raw]) =>
      Some(DeleteGroup(@percent.decode(raw)))
    (Put, ["", "api", "v1", "groups", raw, "members"]) =>
      Some(Members(@percent.decode(raw)))
    (Post, ["", "api", "v1", "groups", raw, "control"]) =>
      Some(Transport(@percent.decode(raw)))
    (Post, ["", "api", "v1", "speakers", raw, "control"]) =>
      Some(Speaker(@percent.decode(raw)))
    _ => None
  }
}

///|
fn expected_revision(header : String?) -> Int64? raise {
  guard header is Some(value) && !value.trim().is_empty() else { return None }
  let trimmed = value.trim()
  let n = if trimmed.has_prefix("\"") &&
    trimmed.has_suffix("\"") &&
    trimmed.length() >= 2 {
    trimmed[1:trimmed.length() - 1]
  } else {
    trimmed
  }
  guard !n.is_empty() && n.iter().all(c => c.is_ascii_digit()) else {
    fail("invalid If-Match")
  }
  Some(@string.parse_int64(n))
}

///|
async fn Multiroom::control(
  self : Multiroom,
  request : @http.Request,
  body : &@io.Reader,
  conn : @http.ServerConnection,
  group : @async.TaskGroup[Unit],
) -> Unit {
  let action = route(request) catch {
    _ => return conn.send_response(400, "Bad Request")
  }
  guard action is Some(action) else {
    return conn.send_response(404, "Not Found")
  }
  let value = if request.meth == Delete {
    Json::empty_object()
  } else {
    let content_type = request.headers
      .get_or_default("content-type", "")
      .to_lower()
    guard content_type.split(";").next() is Some(media) &&
      media.trim() == "application/json" else {
      return reply_json(conn, 415, "Unsupported Media Type", {
        "code": "unsupported_media_type",
      })
    }
    @async.with_timeout(15000, () => {
      if action is Measure(_, "analyze") {
        @json.parse(
          @utf8.decode(read_bounded(body, 23000000)),
          reject_duplicate_keys=true,
        )
      } else if action is (Update(_) | Create) {
        let payload = read_bounded(body, 5900000)
        let json = @json.parse(
          @utf8.decode(payload),
          reject_duplicate_keys=true,
          preserve_number_repr=true,
        )
        if payload.length() > 262144 {
          guard json is { "artwork_base64": String(encoded), .. } &&
            payload.length() - encoded.length() <= 262144 else {
            fail("too much metadata")
          }
        }
        json
      } else if action is (Named(_, _) | EditQueue(_) | Equalizer(_, _)) {
        @json.parse(
          @utf8.decode(read_bounded(body, 262144)),
          reject_duplicate_keys=true,
          preserve_number_repr=true,
        )
      } else {
        read_command(body)
      }
    }) catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        return reply_json(conn, 400, "Bad Request", {
          "code": "invalid_command",
        })
      }
    }
  }
  let expected = expected_revision(request.headers.get("if-match")) catch {
    _ =>
      return reply_json(
        conn,
        400,
        "Bad Request",
        { "code": "invalid_command" },
        revision=self.revision,
      )
  }
  let key = request.headers.get("idempotency-key")
  let before = self.revision
  let (revision, response) = self.change(action, value, expected, group, key?) catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      let revision = self.revision
      let (status, reason, code) = command_error(e)
      return reply_json(
        conn,
        status,
        reason,
        { "code": Json(code), "revision": @core.time_number(revision) },
        revision~,
      )
    }
  }
  if action is Revoke(_) {
    return conn.send_response(204, "No Content")
  }
  let (status, reason) = if action is (Create | Trust) && revision > before {
    (201, "Created")
  } else {
    (200, "OK")
  }
  reply_json(conn, status, reason, response, revision~)
}

///|
fn command_error(e : Error) -> (Int32, String, String) {
  match e {
    StaleRevision => (409, "Conflict", "revision_conflict")
    StaleStream => (409, "Conflict", "stale_stream")
    SaveFailed => (503, "Service Unavailable", "state_save_failed")
    MissingGroup => (404, "Not Found", "group_not_found")
    GroupConflict => (409, "Conflict", "already_exists")
    KeyConflict => (409, "Conflict", "idempotency_conflict")
    UnsupportedCommand => (409, "Conflict", "unsupported_command")
    Offline => (404, "Not Found", "speaker_offline")
    StaleCalibration => (409, "Conflict", "invalid_calibration")
    BusyRoom => (409, "Conflict", "calibration_in_progress")
    _ => (400, "Bad Request", "invalid_command")
  }
}
