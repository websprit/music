///|
async fn with_saved_server(
  path : String,
  run : async (String, Int32) -> Unit,
  source? : String,
) -> Unit {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  @async.with_timeout(8000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        @server.serve(http, udp, source_path?=source, state_path=path)
      })
      run("http://\{http.addr}", http.addr.port())
    }
  })
}

///|
async test "restart restores group, exact file checkpoint and revision before first connection" {
  let dir = @fs.tmpdir(prefix="moonplay-restart")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  let source = dir + "/local.wav"
  let format : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    bit_depth: 16,
    channels: 2,
  }
  let pcm = Bytes::make(192000, 0x11) + Bytes::make(192000, 0x22)
  @fs.write_file(source, format.wav_header(384000L) + pcm)
  with_saved_server(path, source~, (base, _) => {
    let groups = base + "/api/v1/groups"
    let player = groups + "/upstairs/control"
    ignore(
      group_request(
        groups,
        Post,
        {
          "id": "upstairs",
          "name": "楼上",
          "playback_state": "paused",
          "members": ["one", "two"],
          "preserve_volume_offsets": true,
        },
        201,
        1,
        previous=0,
      ),
    )
    ignore(
      group_request(
        player,
        Post,
        { "command": "seek", "position_ms": 1000 },
        200,
        2,
      ),
    )
    ignore(
      group_request(
        player,
        Post,
        { "command": "volume_relative", "volume_relative": -25 },
        200,
        3,
      ),
    )
    ignore(group_request(player, Post, { "command": "toggle_mute" }, 200, 4))
    ignore(
      group_request(
        groups,
        Post,
        { "id": "tone", "source": { "kind": "test-tone", "uri": "tone://440" } },
        201,
        5,
      ),
    )
  })
  with_saved_server(path, source~, (base, port) => {
    assert_true(
      snapshot(base)
      is {
        "revision": 5,
        "speakers": {
          "one": { "group_id": "upstairs", "online": false, .. },
          "two": { "group_id": "upstairs", "online": false, .. },
          ..
        },
        "groups": {
          "upstairs": {
            "name": "楼上",
            "members": ["one", "two"],
            "preserve_volume_offsets": true,
            "volume": 75,
            "muted": true,
            "position_ms": 1000,
            "playback_state": "paused",
            "source": { "kind": "file", .. },
            ..
          },
          "tone": { "source": { "kind": "test-tone", .. }, .. },
          ..
        },
        ..
      },
    )
    let groups = base + "/api/v1/groups"
    let player = groups + "/upstairs/control"
    ignore(
      group_request(player, Post, { "command": "stop" }, 409, 5, previous=4),
    )
    ignore(
      group_request(player, Post, { "command": "unmute" }, 200, 6, previous=5),
    )
    ignore(
      group_request(
        player,
        Post,
        { "command": "volume", "volume": 100 },
        200,
        7,
      ),
    )
    ignore(group_request(player, Post, { "command": "play" }, 200, 8))
    let samples : Array[Byte] = []
    ignore(
      @speaker.receive("127.0.0.1", port, client_id="one", bits=16, limit=5, on_pcm=(
        _,
        frame,
      ) => samples.push(frame.payload[0])),
    )
    assert_eq(samples, [0x22, 0x22, 0x22, 0x22, 0x22])
    ignore(group_request(groups + "/tone", Delete, {}, 200, 9))
    ignore(
      group_request(
        groups + "/upstairs/members",
        Put,
        { "members": ["two"] },
        200,
        10,
      ),
    )
  })
  with_saved_server(path, source~, (base, _) => {
    let result = snapshot(base)
    assert_true(
      result
      is {
        "revision": 10,
        "speakers": {
          "one": { "group_id": "default", "online": false, .. },
          "two": { "group_id": "upstairs", "online": false, .. },
          ..
        },
        "groups": Object(groups),
        ..
      } &&
      !groups.contains("tone"),
    )
  })
}

///|
async test "only one concurrent If-Match can save a revision, all other writers conflict" {
  let dir = @fs.tmpdir(prefix="moonplay-race")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  let mut winner = ""
  with_saved_server(path, (base, _) => {
    let url = base + "/api/v1/groups/default"
    let writes : Array[async () -> Int32] = []
    for i in 0..<12 {
      let name = "group-\{i}"
      writes.push(() => {
        let body : Json = { "name": Json(name) }
        let (resp, _) = @http.request(
          url,
          Patch,
          { "If-Match": "\"0\"", "Content-Type": "application/json" },
          body.stringify(),
        )
        assert_eq(resp.headers.get("etag"), Some("\"1\""))
        if resp.code == 200 {
          winner = name
        }
        resp.code
      })
    }
    let codes = @async.all(writes)
    assert_eq(codes.filter(code => code == 200).length(), 1)
    assert_eq(codes.filter(code => code == 409).length(), 11)
  })
  with_saved_server(path, (base, _) => {
    assert_true(
      snapshot(base)
      is {
        "revision": 1,
        "groups": { "default": { "name": String(name), .. }, .. },
        ..
      } &&
      name == winner,
    )
  })
}

///|
async test "unwritable snapshot returns 503, preserves ETag and retries with same precondition" {
  let dir = @fs.tmpdir(prefix="moonplay-failure")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/rooms.json"
  with_saved_server(path, (base, _) => {
    let url = base + "/api/v1/groups/default/control"
    let pause : Json = { "command": "pause" }
    ignore(
      group_request(url, Post, { "command": "volume", "volume": 42 }, 200, 1),
    )
    @fs.rename(path, dir + "/previous")
    @fs.mkdir(path)
    let error = group_request(url, Post, pause, 503, 1, previous=1)
    assert_true(error is { "code": "state_save_failed", .. })
    assert_true(
      snapshot(base)
      is {
        "revision": 1,
        "groups": {
          "default": { "playback_state": "playing", "volume": 42, .. },
          ..
        },
        ..
      },
    )
    @fs.rmdir(path)
    @fs.rename(dir + "/previous", path)
    ignore(group_request(url, Post, pause, 200, 2, previous=1))
  })
  with_saved_server(path, (base, _) => {
    assert_true(
      snapshot(base)
      is {
        "revision": 2,
        "groups": {
          "default": { "playback_state": "paused", "volume": 42, .. },
          ..
        },
        ..
      },
    )
  })
}
