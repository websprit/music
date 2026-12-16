///|
/// Compare with the Rust reference application's tests/control_api_parity.rs. The same
/// helper verifies stale writes do not advance the current ETag.
async fn group_request(
  url : String,
  meth : @http.RequestMethod,
  body : Json,
  expected : Int32,
  revision : Int32,
  previous? : Int32,
) -> Json {
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/json",
  }
  if previous is Some(n) {
    headers["If-Match"] = "\"\{n}\""
  }
  let (resp, data) = @http.request(
    url,
    meth,
    headers,
    if meth == Delete {
      ""
    } else {
      body.stringify()
    },
  )
  assert_eq(resp.code, expected)
  assert_eq(resp.headers.get("etag"), Some("\"\{revision}\""))
  data.json()
}

///|
async test "group revisions, validation, offline membership, return to default and deletion" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let base = "http://\{http.addr}/api/v1"
  let groups = base + "/groups"
  let url = groups + "/kitchen"
  @async.with_timeout(5000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => @server.serve(http, udp))
      let (resp, _) = @http.get(base + "/snapshot")
      assert_eq(resp.headers.get("etag"), Some("\"0\""))
      let spec : Json = {
        "id": "kitchen",
        "name": "Kitchen",
        "source": { "kind": "test-tone", "uri": "tone://440" },
      }
      let created = group_request(groups, Post, spec, 201, 1)
      assert_true(
        created
        is {
          "snapshot": {
            "groups": {
              "kitchen": {
                "name": "Kitchen",
                "source": { "uri": "tone://440", .. },
                ..
              },
              ..
            },
            ..
          },
          ..
        },
      )
      ignore(group_request(groups, Post, spec, 409, 1))
      ignore(
        group_request(
          groups,
          Post,
          { "id": "other", "source": { "kind": "file", "uri": "other.wav" } },
          400,
          1,
        ),
      )
      let renamed = group_request(
        url,
        Patch,
        { "name": "Kitchen pair", "playback_state": "paused" },
        200,
        2,
        previous=1,
      )
      assert_true(
        renamed
        is {
          "snapshot": {
            "groups": {
              "kitchen": {
                "name": "Kitchen pair",
                "playback_state": "paused",
                ..
              },
              ..
            },
            ..
          },
          ..
        },
      )
      let invalid = group_request(url, Patch, { "position_ms": 15 }, 400, 2)
      assert_true(invalid is { "code": "invalid_command", .. })
      let members = url + "/members"
      ignore(
        group_request(members, Put, { "members": ["b", "a", " a "] }, 400, 2),
      )
      let response = group_request(
        members,
        Put,
        { "members": ["b", "a", "🎧", "书房", "a2", "\ue001"] },
        200,
        3,
        previous=2,
      )
      assert_true(
        response
        is {
          "snapshot": {
            "groups": {
              "kitchen": {
                "members": ["a", "a2", "b", "书房", "\ue001", "🎧"],
                ..
              },
              ..
            },
            "speakers": {
              "a": { "online": false, "group_id": "kitchen", .. },
              ..
            },
            ..
          },
          ..
        },
      )
      let stale = group_request(
        members,
        Put,
        { "members": [] },
        409,
        3,
        previous=2,
      )
      assert_true(stale is { "code": "revision_conflict", "revision": 3, .. })
      ignore(group_request(url, Delete, Json::null(), 400, 3))
      let empty = group_request(members, Put, { "members": [] }, 200, 4)
      assert_true(
        empty
        is {
          "snapshot": {
            "groups": {
              "default": {
                "members": ["a", "a2", "b", "书房", "\ue001", "🎧"],
                ..
              },
              "kitchen": { "members": [], .. },
              ..
            },
            ..
          },
          ..
        },
      )
      ignore(group_request(url, Delete, Json::null(), 200, 5))
      ignore(group_request(url, Delete, Json::null(), 404, 5))
      ignore(group_request(groups + "/default", Delete, Json::null(), 400, 5))
    }
  })
}

///|
async test "two independent timelines, transfer paused speaker to active group and retain membership on reconnect" {
  let dir = @fs.tmpdir(prefix="moonplay-groups")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.wav"
  let fmt : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
  }
  let tone1 = Bytes::make(192000 * 5, 0x11)
  let tone2 = Bytes::make(192000 * 5, 0x22)
  @fs.write_file(path, fmt.wav_header(1920000L) + tone1 + tone2)
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let base = "http://\{http.addr}"
  let groups = base + "/api/v1/groups"
  let kitchen = groups + "/kitchen"
  @async.with_timeout(9000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        @server.serve(http, udp, source_path=path)
      })
      ignore(
        group_request(
          groups,
          Post,
          { "id": "kitchen", "playback_state": "paused", "members": ["beta"] },
          201,
          1,
        ),
      )
      ignore(
        group_request(
          kitchen + "/control",
          Post,
          { "command": "seek", "position_ms": 5000 },
          200,
          2,
        ),
      )
      let mut alpha = 0
      let seen : Array[Byte] = []
      let mut starts = 0
      let a = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="alpha",
          bits=16,
          limit=130,
          on_pcm=(_, frame) => {
            assert_eq(frame.payload[0], b'\x11')
            alpha += 1
          },
        )
      })
      let b = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="beta",
          bits=16,
          limit=16,
          codec="flac",
          on_format=_ => starts += 1,
          on_pcm=(_, frame) => seen.push(frame.payload[0]),
        )
      })
      while alpha < 4 {
        @async.sleep(5)
      }
      assert_eq(starts, 0)
      ignore(
        group_request(kitchen + "/control", Post, { "command": "play" }, 200, 3),
      )
      while seen.length() < 4 {
        @async.sleep(5)
      }
      assert_eq(seen[0], b'\x22')
      ignore(
        group_request(
          kitchen + "/control",
          Post,
          { "command": "pause" },
          200,
          4,
        ),
      )
      @async.sleep(100)
      let before = seen.length()
      let progress = alpha
      @async.sleep(160)
      assert_eq(seen.length(), before)
      assert_true(alpha > progress)
      let moved = group_request(
        kitchen + "/members",
        Put,
        { "members": [] },
        200,
        5,
      )
      assert_true(
        moved
        is {
          "snapshot": {
            "groups": { "default": { "members": ["alpha", "beta"], .. }, .. },
            ..
          },
          ..
        },
      )
      let br = b.wait()
      assert_eq(br.dropped, 0)
      assert_eq(starts, 2)
      assert_eq(seen.last(), Some(b'\x11'))
      assert_true(br.udp_samples > 0)
      while !(snapshot(base)
            is { "speakers": { "beta": { "online": false, .. }, .. }, .. }) {
        @async.sleep(5)
      }
      ignore(
        group_request(
          kitchen + "/members",
          Put,
          { "members": ["beta"] },
          200,
          6,
        ),
      )
      ignore(
        group_request(kitchen + "/control", Post, { "command": "play" }, 200, 7),
      )
      let rejoined = @speaker.receive(
        "127.0.0.1",
        http.addr.port(),
        client_id="beta",
        limit=3,
        bits=16,
        on_pcm=(_, frame) => assert_eq(frame.payload[0], b'\x22'),
      )
      assert_eq(rejoined.chunks, 3)
      let ar = a.wait()
      assert_eq(ar.dropped, 0)
      assert_eq(ar.last_pts_us - ar.first_pts_us, 2580000L)
    }
  })
}
