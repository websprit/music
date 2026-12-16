///|
priv enum Action {
  Create
  Update(String)
  DeleteGroup(String)
  Members(String)
  Transport(String)
  Speaker(String)
}

///|
fn route(request : @http.Request) -> Action? raise {
  let parts = request.path.split("/").to_array()
  match (request.meth, parts) {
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
  let value = if action is DeleteGroup(_) {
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
    @async.with_timeout(4000, () => read_command(body)) catch {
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
  if action is Speaker(id) {
    return self.speaker_command(id, value, conn)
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
  let (revision, response) = self.change(action, value, expected, group) catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      let revision = self.revision
      let (status, reason, code) = match e {
        StaleRevision => (409, "Conflict", "revision_conflict")
        SaveFailed => (503, "Service Unavailable", "state_save_failed")
        MissingGroup => (404, "Not Found", "group_not_found")
        GroupConflict => (409, "Conflict", "already_exists")
        _ => (400, "Bad Request", "invalid_command")
      }
      return reply_json(
        conn,
        status,
        reason,
        { "code": Json(code), "revision": @core.time_number(revision) },
        revision~,
      )
    }
  }
  let (status, reason) = if action is Create {
    (201, "Created")
  } else {
    (200, "OK")
  }
  reply_json(conn, status, reason, response, revision~)
}
