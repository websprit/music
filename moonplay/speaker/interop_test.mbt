///|
async fn post_command(url : String, command : String, code : Int32) -> Unit {
  let (response, _) = @http.post(url, command, headers={
    "Content-Type": "application/json",
  })
  assert_eq(response.code, code)
}

///|
async fn snapshot(base : String) -> Json {
  let (response, data) = @http.get(base + "/api/v1/snapshot")
  assert_eq(response.code, 200)
  @json.parse(data.text())
}

///|
async test "HTTP control reaches buffered PCM, reports applied state, rejects invalid commands and duplicate IDs" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let base = "http://\{http.addr}"
  let endpoint = base + "/api/v1/speakers/kitchen/control"
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => @server.serve(http, udp))
      let (health, _) = @http.get(base + "/healthz")
      assert_eq(health.code, 200)
      post_command(endpoint, "{\"command\":\"mute\",\"mute\":true}", 404)
      let mut silent = 0
      let mut audible = 0
      let listener = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="kitchen",
          limit=45,
          bits=16,
          on_pcm=(_, frame) => {
            if frame.payload == Bytes::make(frame.payload.length(), 0) {
              silent += 1
            } else {
              audible += 1
            }
          },
        )
      })
      while !(snapshot(base)
            is { "speakers": { "kitchen": { "online": true, .. }, .. }, .. }) {
        @async.sleep(10)
      }
      let duplicate = Some(
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="kitchen",
          limit=1,
          on_pcm=(_, _) => (),
        ),
      ) catch {
        err => {
          if @async.is_being_cancelled() {
            raise err
          }
          assert_true(err.to_string().contains("duplicate_client_id"))
          None
        }
      }
      assert_true(duplicate is None)
      let (bad_type, _) = @http.post(endpoint, "{}")
      assert_eq(bad_type.code, 415)
      post_command(endpoint, "{\"command\":\"volume\",\"volume\":101}", 400)
      post_command(
        endpoint, "{\"command\":\"volume\",\"volume\":1,\"mute\":false}", 400,
      )
      post_command(endpoint, "{\"command\":\"volume\",\"volume\":0}", 200)
      post_command(endpoint, "{\"command\":\"mute\",\"mute\":true}", 200)
      while !(snapshot(base)
            is {
              "speakers": { "kitchen": { "volume": 0, "muted": true, .. }, .. },
              ..
            }) {
        @async.sleep(10)
      }
      while silent < 3 {
        @async.sleep(10)
      }
      post_command(endpoint, "{\"command\":\"volume\",\"volume\":100}", 200)
      post_command(endpoint, "{\"command\":\"mute\",\"mute\":false}", 200)
      while !(snapshot(base)
            is {
              "speakers": {
                "kitchen": { "volume": 100, "muted": false, .. },
                ..
              },
              ..
            }) {
        @async.sleep(10)
      }
      let report = listener.wait()
      assert_true(audible > 0)
      assert_eq(silent + audible, 45)
      assert_eq(report.dropped, 0)
      while snapshot(base) is { "speakers": { "kitchen": _, .. }, .. } {
        @async.sleep(10)
      }
      let next = @speaker.receive(
        "127.0.0.1",
        http.addr.port(),
        client_id="kitchen",
        limit=1,
        on_pcm=(_, frame) => {
          assert_false(frame.payload == Bytes::make(frame.payload.length(), 0))
        },
      )
      assert_eq(next.chunks, 1)
    }
  })
}

///|
async test "44.1 kHz WAV is bit exact through PCM and can simultaneously feed a resampled Opus speaker" {
  let path = @fs.tmpdir(prefix="moonplay-wav")
  defer @fs.rmdir(path, recursive=true)
  let format : @core.AudioFormat = {
    codec: "pcm",
    channels: 2,
    sample_rate: 44100,
    bit_depth: 16,
  }
  let data = Bytes::makei(882 * 4, i => {
    if i % 40 < 20 {
      b'\x10'
    } else {
      b'\xf0'
    }
  })
  let source = path + "/source.wav"
  @fs.write_file(source, format.wav_header(data.length().to_int64()) + data)
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        @server.serve(http, udp, source_path=source)
      })
      let pcm = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="pcm",
          limit=10,
          bits=16,
          on_pcm=(fmt, frame) => {
            assert_true(fmt == format)
            assert_true(frame.payload == data)
          },
        )
      })
      if @opus.Encoder::new() is Some(_) {
        let decoded = @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="opus",
          limit=10,
          codec="opus",
          on_pcm=(fmt, frame) => {
            assert_eq(fmt.codec, "pcm")
            assert_eq(fmt.sample_rate, 48000)
            assert_eq(fmt.bit_depth, 16)
            assert_eq(frame.payload.length(), 3840)
            assert_false(frame.payload == Bytes::make(3840, 0))
          },
        )
        assert_eq(decoded.frames, 9600L)
        assert_eq(decoded.dropped, 0)
        let delta = pcm.wait().first_pts_us - decoded.first_pts_us
        assert_eq((delta % 20000L + 20000L) % 20000L, 6863L)
      }
      let report = pcm.wait()
      assert_eq(report.frames, 8820L)
      assert_eq(report.dropped, 0)
    }
  })
}
