///|
fn constant_clip(id : String, value : Byte) -> @server.PcmSource {
  {
    id,
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
    frames: 96000L,
    read_at: (_, n) => Bytes::make(n * 4, value),
  }
}

///|
async test "two rooms have independent tracks and a failed replacement leaves the current stream running" {
  let mut port = 0
  @async.with_timeout(8000, () => {
    @server.run(
      pcm=constant_clip("base", 0x11),
      clips={
        "song-b": constant_clip("different", 0x22),
        "song-c": constant_clip("last", 0x33),
      },
      on_ready=a => port = a.http.port(),
      await_stop=() => {
        let base = "http://127.0.0.1:\{port}/api/v1/groups"
        ignore(
          group_request(
            base,
            Post,
            {
              "id": "study",
              "members": ["b"],
              "source": { "kind": "pcm", "uri": "song-b" },
            },
            201,
            1,
          ),
        )
        let seen : Array[Byte] = []
        let independent : Array[Byte] = []
        @async.with_task_group() <| group => {
          group.spawn_bg(() => {
            ignore(
              @speaker.receive(
                "127.0.0.1",
                port,
                client_id="a",
                bits=16,
                limit=12,
                on_pcm=(_, f) => seen.push(f.payload[0]),
              ),
            )
          })
          group.spawn_bg(() => {
            ignore(
              @speaker.receive(
                "127.0.0.1",
                port,
                client_id="b",
                bits=16,
                limit=55,
                on_pcm=(_, f) => independent.push(f.payload[0]),
              ),
            )
          })
          while seen.length() < 3 || independent.length() < 2 {
            @async.sleep(2)
          }
          ignore(
            group_request(
              base + "/default",
              Patch,
              { "source": { "kind": "pcm", "uri": "missing" } },
              400,
              1,
            ),
          )
          ignore(
            group_request(
              base + "/default",
              Patch,
              {
                "source": { "kind": "pcm", "uri": "song-c" },
                "metadata": { "title": "Third" },
              },
              200,
              2,
            ),
          )
        }
        assert_eq(seen.get(0), Some(b'\x11'))
        assert_eq(seen.last(), Some(b'\x33'))
        assert_eq(independent, Array::make(55, b'\x22'))
      },
    )
  })
}

///|
async test "host-pushed PCM reaches a real player, drains its last short packet and rejects stale writes" {
  let mut port = 0
  @async.with_timeout(5500, () => {
    @server.run(on_ready=a => port = a.http.port(), await_stop=() => {
      let base = "http://127.0.0.1:\{port}"
      let url = base + "/api/v1/groups/default"
      let started = group_request(
        url,
        Patch,
        {
          "source": {
            "kind": "pcm",
            "uri": "live",
            "sample_rate": 48000,
            "channels": 1,
            "bit_depth": 16,
          },
        },
        200,
        1,
      )
      guard started
        is {
          "snapshot": {
            "groups": {
              "default": { "live": { "stream_id": String(id), .. }, .. },
              ..
            },
            ..
          },
          ..
        } else {
        fail("no live stream")
      }
      async fn send(serial : String, bytes : Bytes, expected : Int32) -> Unit {
        let (res, _) = @http.post(url + "/pcm/push", bytes, headers={
          "X-Stream-Id": serial,
          "Content-Type": "application/octet-stream",
        })
        assert_eq(res.code, expected)
      }
      send("stale", b"12", 409)
      send(id, b"1", 400)
      send(id, Bytes::make(200000, 1), 429)
      send(id, Bytes::make(1920, 0x22), 200)
      ignore(
        group_request(
          url + "/control",
          Post,
          { "command": "flush", "stream_id": Json(id) },
          200,
          2,
        ),
      )
      send(id, Bytes::make(1000, 0x11), 200)
      send(id, Bytes::make(930, 0x11), 200)
      ignore(
        group_request(
          url + "/control",
          Post,
          { "command": "end", "stream_id": Json(id) },
          200,
          3,
        ),
      )
      send(id, b"12", 409)
      let data : Array[Bytes] = []
      ignore(
        @speaker.receive("127.0.0.1", port, bits=16, limit=2, on_pcm=(_, f) => {
          data.push(f.payload.to_owned())
        }),
      )
      assert_true(data[0] == Bytes::make(3840, 0x11))
      assert_true(data[1] == Bytes::make(20, 0x11) + Bytes::make(3820, 0))
      while !(snapshot(base)
            is {
              "groups": { "default": { "playback_state": "stopped", .. }, .. },
              ..
            }) {
        @async.sleep(5)
      }
    })
  })
}

///|
async test "event subscriber receives replay followed by the next commit" {
  let mut port = 0
  @async.with_timeout(3500, () => {
    @server.run(on_ready=a => port = a.http.port(), await_stop=() => {
      let url = "http://127.0.0.1:\{port}/api/v1/groups"
      ignore(group_request(url, Post, { "id": "first" }, 201, 1))
      let ws = @websocket.connect(
        "ws://127.0.0.1:\{port}/api/v1/events?after_revision=0",
      )
      defer ws.close()
      ignore(group_request(url, Post, { "id": "second" }, 201, 2))
      assert_true(
        ws.recv().read_all().json()
        is { "type": "group.created", "group_id": "first", "revision": 1, .. },
      )
      assert_true(
        ws.recv().read_all().json()
        is { "type": "group.created", "group_id": "second", "revision": 2, .. },
      )
    })
  })
}
