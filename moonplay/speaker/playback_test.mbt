///|
async test "paused WAV, play, seek and stop work over one loopback session" {
  let dir = @fs.tmpdir(prefix="moonplay-transport")
  defer @fs.rmdir(dir, recursive=true)
  let source = dir + "/track.wav"
  let fmt : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
  }
  let raw = Bytes::make(192000, 0x11) + Bytes::make(192000, 0x22)
  @fs.write_file(source, fmt.wav_header(384000L) + raw)
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let base = "http://\{http.addr}"
  let url = base + "/api/v1/groups/default/control"
  @async.with_timeout(8000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        @server.serve(http, udp, source_path=source)
      })
      post_command(url, "{\"command\":\"pause\"}", 200)
      post_command(url, "{\"command\":\"play\",\"volume\":1}", 400)
      post_command(url, "{\"command\":\"seek\",\"position_ms\":0.1}", 400)
      post_command(url, "{\"command\":\"seek\",\"position_ms\":1100}", 200)
      post_command(
        url, "{\"command\":\"seek_relative\",\"position_ms\":-100}", 200,
      )
      post_command(
        base + "/api/v1/groups/missing/control",
        "{\"command\":\"play\"}",
        404,
      )
      let samples : Array[Byte] = []
      let mut starts = 0
      let listener = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="one",
          limit=16,
          bits=16,
          on_format=_ => starts += 1,
          on_pcm=(_, frame) => samples.push(frame.payload[0]),
        )
      })
      while !(snapshot(base) is { "speakers": { "one": _, .. }, .. }) {
        @async.sleep(10)
      }
      assert_true(
        snapshot(base)
        is {
          "groups": {
            "default": {
              "playback_state": "paused",
              "duration_ms": 2000,
              "position_ms": 1000,
              "seekable": true,
              ..
            },
            ..
          },
          ..
        },
      )
      assert_eq(starts, 0)
      post_command(url, "{\"command\":\"play\"}", 200)
      while samples.length() < 2 {
        @async.sleep(5)
      }
      assert_eq(samples[0], b'\x22')
      post_command(url, "{\"command\":\"seek\",\"position_ms\":0}", 200)
      while samples.last() != Some(b'\x11') {
        @async.sleep(5)
      }
      assert_eq(starts, 1)
      post_command(url, "{\"command\":\"stop\"}", 200)
      @async.sleep(80)
      let before = samples.length()
      assert_true(
        snapshot(base)
        is {
          "groups": {
            "default": { "position_ms": 0, "playback_state": "stopped", .. },
            ..
          },
          ..
        },
      )
      @async.sleep(650)
      assert_eq(samples.length(), before)
      post_command(url, "{\"command\":\"play\"}", 200)
      let report = listener.wait()
      assert_eq(starts, 2)
      assert_eq(report.chunks, 16)
      assert_eq(report.dropped, 0)
      assert_eq(samples.last(), Some(b'\x11'))
    }
  })
}
