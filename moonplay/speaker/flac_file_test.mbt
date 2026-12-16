///|
/// Two complete 20 ms blocks. Mark the second one bad to verify a fault
/// after open does not kill the device and control endpoints.
fn recording(broken : Bool) -> Bytes raise {
  let enc = @flac.Stream::new({
    codec: "pcm",
    sample_rate: 48000,
    bit_depth: 16,
    channels: 2,
  })
  let h = enc.header()
  let info = h[:24].to_owned() + b"\x07\x80" + h[26:].to_owned()
  let one = enc.encode(Bytes::make(3840, 0x31), 0)
  let two = enc.encode(Bytes::make(3840, 0x62), 1)
  info + one + (if broken { two[:two.length() - 1].to_owned() } else { two })
}

///|
async test "FLAC file to live FLAC to PCM after exact seek and wrap on the same sample" {
  let dir = @fs.tmpdir(prefix="moonplay-flac-loop")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/track.flac"
  @fs.write_file(path, recording(false))
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  @async.with_timeout(5000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        @server.serve(http, udp, source_path=path)
      })
      post_command(
        "http://\{http.addr}/api/v1/groups/default/control",
        "{\"command\":\"seek\",\"position_ms\":10}",
        200,
      )
      let mut n = 0
      let report = @speaker.receive(
        "127.0.0.1",
        http.addr.port(),
        codec="flac",
        bits=16,
        limit=10,
        on_pcm=(_, f) => {
          let (a, b) = if n % 2 == 0 {
            (b'\x31', b'\x62')
          } else {
            (b'\x62', b'\x31')
          }
          assert_true(f.payload == Bytes::make(1920, a) + Bytes::make(1920, b))
          n += 1
        },
      )
      assert_eq(report.frames, 9600L)
      assert_eq(report.dropped, 0)
    }
  })
}

///|
async test "a damaged later FLAC block stops playback and leaves HTTP control responsive" {
  let dir = @fs.tmpdir(prefix="moonplay-flac-damaged")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/broken.flac"
  @fs.write_file(path, recording(true))
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let base = "http://\{http.addr}"
  @async.with_timeout(4000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        @server.serve(http, udp, source_path=path)
      })
      group.spawn_bg(no_wait=true, () => {
        ignore(
          @speaker.receive("127.0.0.1", http.addr.port(), limit=1, on_pcm=(_, _) => {
            fail("unexpected PCM")
          }),
        )
      })
      while !(snapshot(base)
            is {
              "groups": {
                "default": {
                  "playback_state": "stopped",
                  "source_error": "read_failed",
                  ..
                },
                ..
              },
              ..
            }) {
        @async.sleep(10)
      }
      let (resp, _) = @http.get(base + "/healthz")
      assert_eq(resp.code, 200)
      post_command(
        base + "/api/v1/groups/default/control",
        "{\"command\":\"seek\",\"position_ms\":10}",
        200,
      )
      assert_true(
        snapshot(base)
        is { "groups": { "default": { "source_error": Null, .. }, .. }, .. },
      )
    }
  })
}
