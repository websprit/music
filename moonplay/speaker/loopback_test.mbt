///|
/// Use ephemeral loopback ports. Compare audio at identical server times even
/// if the two speakers connect on opposite sides of a 20 ms tick.
async test "two players share a timeline over UDP and WebSocket, at 16 and 24 bits" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let left : Map[Int64, Bytes] = Map([])
  let right : Map[Int64, Bytes] = Map([])
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => @server.serve(http, udp))
      let first = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="one",
          limit=12,
          bits=16,
          udp=false,
          on_pcm=(fmt, frame) => {
            assert_eq(fmt.bit_depth, 16)
            left[frame.timestamp_us] = frame.payload.to_owned()
          },
        )
      })
      let second = @speaker.receive(
        "127.0.0.1",
        http.addr.port(),
        client_id="二号",
        limit=12,
        bits=24,
        on_pcm=(fmt, frame) => {
          assert_eq(fmt.bit_depth, 24)
          right[frame.timestamp_us] = frame.payload.to_owned()
        },
      )
      let first = first.wait()
      assert_true(first.ws_samples > 0)
      assert_eq(first.udp_samples, 0)
      assert_true(second.udp_samples > 0)
      assert_eq(first.frames, 11520L)
      assert_eq(second.frames, 11520L)
      assert_eq(first.bytes, 46080L)
      assert_eq(second.bytes, 69120L)
      assert_eq(first.last_pts_us - first.first_pts_us, 220000L)
      assert_eq(second.last_pts_us - second.first_pts_us, 220000L)
      assert_eq(first.dropped + second.dropped, 0)
    }
  })
  let mut matches = 0
  for t, pcm16 in left {
    guard right.get(t) is Some(pcm24) else { continue }
    let converted = Bytes::makei(pcm16.length(), i => {
      let base = i / 2 * 3
      let u = pcm24[base].to_int() +
        256 * pcm24[base + 1].to_int() +
        65536 * pcm24[base + 2].to_int()
      let s = if u >= 8388608 { u - 16777216 } else { u }
      let rounded = (s.to_double() / 256.0 + 0.5).floor().to_int().min(32767)
      (rounded >> (i % 2 * 8)).to_byte()
    })
    assert_eq(pcm16, converted)
    assert_false(pcm16 == Bytes::make(pcm16.length(), 0))
    matches += 1
  }
  assert_true(matches > 0)
}
