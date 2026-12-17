///|
async test "Range requests are contiguous, support ordinary servers, and reject bad offsets or changed ETags" {
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let dir = @fs.tmpdir(prefix="moonplay-network")
  defer @fs.rmdir(dir, recursive=true)
  let n = 1048576
  let payload = Bytes::make(n, 0x21) + b"last"
  let mut reads = 0
  let secret = "Bearer only-in-memory"
  @async.with_timeout(8000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        server.run_forever(allow_failure=true) <| ((req, _, conn) => {
          if req.headers.get("authorization") != Some(secret) {
            return conn.send_response(401, "Unauthorized")
          }
          reads += 1
          if req.path == "/full" {
            conn.send_response(200, "OK")
            return conn.write(payload)
          }
          if req.path == "/redirect" {
            return conn.send_response(302, "Found", extra_headers={
              "Location": "/full",
            })
          }
          let first = req.headers.get("range") == Some("bytes=0-1048575")
          if !first &&
            (
              req.headers.get("range") != Some("bytes=1048576-2097151") ||
              req.headers.get("if-range") != Some("\"one\"")
            ) {
            return conn.send_response(400, "Bad Request")
          }
          let range = if first {
            "bytes 0-1048575/1048580"
          } else if req.path == "/bad" {
            "bytes 1048575-1048578/1048580"
          } else {
            "bytes 1048576-1048579/1048580"
          }
          let tag = if !first && req.path == "/changed" {
            "\"two\""
          } else {
            "\"one\""
          }
          conn.send_response(206, "Partial Content", extra_headers={
            "Content-Range": range,
            "ETag": tag,
          })
          conn.write(
            if first {
              payload[:n].to_owned()
            } else {
              payload[n:].to_owned()
            },
          )
        })
      })
      let url = "http://\{server.addr}"
      let auth = track_headers({
        "http_headers": { "Authorization": Json(secret) },
      })
      for name in ["full", "partial"] {
        fetch_audio(url + "/" + name, dir + "/" + name, auth)
        assert_eq(@fs.read_file(dir + "/" + name).binary(), payload)
      }
      for name in ["bad", "changed", "redirect"] {
        let ok = try {
          fetch_audio(url + "/" + name, dir + "/" + name, auth)
          true
        } catch {
          e => if @async.is_being_cancelled() { raise e } else { false }
        }
        assert_false(ok)
      }
      assert_eq(reads, 8)
    }
  })
}

///|
async test "network headers stay in memory without escaping through playlists, events or disk" {
  let m = Multiroom::new(None, @transport.now_us())
  m.media = { ..m.media, origins: ["http://example.test"], }
  let spec : Json = {
    "kind": "http",
    "uri": "http://example.test/a.wav",
    "http_headers": { "Cookie": "secret-test-value" },
  }
  let list = Playlist::parse({ "tracks": [spec] })
  m.default_room.playlist = Some(list)
  m.default_room.track = { ..m.default_room.track, spec: Some(spec), }
  @async.with_task_group() <| group => {
    let (_, reply) = m.change(
      Named("personal", false),
      { "tracks": [spec] },
      None,
      group,
    )
    assert_true(
      reply
      is {
        "event": {
          "type": "playlist.saved",
          "revision": 1,
          "snapshot": { "revision": 1, .. },
          ..
        },
        ..
      },
    )
    assert_false(reply.stringify().contains("secret-test-value"))
  }
  let saved = Json(m.checkpoint("tone", 0L)).stringify()
  assert_false(saved.contains("http_headers"))
  assert_false(saved.contains("secret-test-value"))
  assert_true(m.playlists.get("personal").unwrap().tracks[0] == spec)
  for
    raw in [
      { "Host": "other" },
      { "Range": "bytes=0-1" },
      { "x-test": "value\nInjected: true" },
      { "connection": "close" },
    ] {
    assert_true(
      (Some(track_headers({ "http_headers": raw })) catch { _ => None }) is None,
    )
  }
}
