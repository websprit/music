///|
async test "automatic playlist transitions deliver both tracks at contiguous PTS and stop after the final packet" {
  for rate in [48000, 44100, 96000] {
    let mut port = 0
    let a = { ..constant_clip("a", 0x11), frames: 14400L, }
    let b = {
      ..constant_clip("b", 0x33),
      sample_rate: rate,
      frames: (rate * 3 / 10).to_int64(),
    }
    @async.with_timeout(5500, () => {
      @server.run(
        clips={ "a": a, "b": b },
        on_ready=addr => port = addr.http.port(),
        await_stop=() => {
          let base = "http://127.0.0.1:\{port}"
          let target = base + "/api/v1/groups/default"
          let playlist : Json = {
            "tracks": [
              { "kind": "pcm", "uri": "a" },
              { "kind": "pcm", "uri": "b" },
            ],
            "repeat": "off",
          }
          ignore(
            group_request(
              target,
              Patch,
              { "playlist": playlist, "dsp": { "crossfade_ms": 100 } },
              200,
              1,
            ),
          )
          let data : Array[Int32] = []
          let mut last = 0L
          let mut starts = 0
          let report = @speaker.receive(
            "127.0.0.1",
            port,
            limit=25,
            bits=16,
            keep_late=true,
            on_format=_ => starts += 1,
            on_pcm=(_, f) => {
              if last > 0L {
                assert_true((f.timestamp_us - last - 20000L).abs() <= 400L)
              }
              last = f.timestamp_us
              data.push(f.payload[1].to_int())
            },
          )
          assert_eq(starts, 1)
          assert_eq(report.chunks, 25)
          assert_eq(data[0], 17)
          assert_eq(data[9], 17)
          assert_true(data[12] > 17 && data[12] < 51)
          assert_eq(data[15], 51)
          assert_eq(data[24], 51)
          while !(snapshot(base)
                is {
                  "groups": {
                    "default": {
                      "playback_state": "stopped",
                      "playlist": { "current_index": 1, .. },
                      ..
                    },
                    ..
                  },
                  ..
                }) {
            @async.sleep(10)
          }
        },
      )
    })
  }
}

///|
async test "a named playlist, queue edits and shuffle order persist across app restarts" {
  let dir = @fs.tmpdir(prefix="moonplay-orders")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/state"
  let mut port = 0
  let tracks : Array[Json] = [
    { "kind": "pcm", "uri": "a" },
    { "kind": "pcm", "uri": "b" },
  ]
  for pass in 0..<2 {
    @server.run(
      clips={ "a": constant_clip("a", 0x11), "b": constant_clip("b", 0x33) },
      state_path=path,
      on_ready=a => port = a.http.port(),
      await_stop=() => {
        let base = "http://127.0.0.1:\{port}"
        let url = base + "/api/v1/groups/default"
        if pass == 0 {
          ignore(
            group_request(
              base + "/api/v1/playlists/test",
              Put,
              { "tracks": Json::array(tracks), "repeat": "all" },
              200,
              1,
            ),
          )
          ignore(group_request(url, Patch, { "playlist": "test" }, 200, 2))
          ignore(
            group_request(
              url + "/control",
              Post,
              { "command": "shuffle" },
              200,
              3,
            ),
          )
          ignore(
            group_request(
              url + "/queue",
              Post,
              { "command": "play_next", "tracks": [tracks[1]] },
              200,
              4,
            ),
          )
          ignore(
            group_request(url + "/control", Post, { "command": "next" }, 200, 5),
          )
          ignore(
            group_request(
              url + "/queue",
              Post,
              { "command": "move", "from_index": 1, "to_index": 2 },
              200,
              6,
            ),
          )
          ignore(
            group_request(
              url + "/queue",
              Post,
              { "command": "remove", "index": 0 },
              200,
              7,
            ),
          )
          ignore(
            group_request(
              url + "/queue",
              Post,
              { "command": "remove", "index": 8 },
              400,
              7,
            ),
          )
        }
        assert_true(
          snapshot(base)
          is {
            "groups": {
              "default": {
                "playlist": {
                  "current_index": 1,
                  "tracks": [_, _],
                  "repeat": "all",
                  "shuffle": true,
                  ..
                },
                ..
              },
              ..
            },
            ..
          },
        )
        if pass == 1 {
          ignore(
            @speaker.receive("127.0.0.1", port, limit=4, bits=16, on_pcm=(_, f) => {
              assert_eq(f.payload[1], b'\x33')
            }),
          )
          ignore(
            group_request(url + "/queue", Post, { "command": "clear" }, 200, 8),
          )
          assert_true(
            snapshot(base)
            is {
              "groups": {
                "default": {
                  "source": { "kind": "none", .. },
                  "playback_state": "stopped",
                  ..
                },
                ..
              },
              ..
            },
          )
          ignore(
            group_request(url + "/control", Post, { "command": "play" }, 400, 8),
          )
          ignore(
            group_request(base + "/api/v1/playlists/test", Delete, {}, 200, 9),
          )
        }
      },
    )
  }
}
