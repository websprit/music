///|
async test "restart server on the same port, resync, keep mute and the original total chunk limit" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let first = @http.Server(addr, reuse_addr=true)
  defer first.close()
  let listen = first.addr
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  @async.with_timeout(8000, () => {
    @async.with_task_group() <| group => {
      let old = group.spawn(no_wait=true, () => @server.serve(first, udp))
      let base = "http://\{listen}"
      let mut delivered = 0
      let delays : Array[Int32] = []
      let mut starts = 0
      let mut muted = 0
      let player = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          listen.port(),
          client_id="restart",
          codec="flac",
          bits=16,
          limit=20,
          max_retries=1,
          on_retry=ms => delays.push(ms),
          on_format=_ => starts += 1,
          on_pcm=(_, frame) => {
            delivered += 1
            if frame.payload == Bytes::make(frame.payload.length(), 0) {
              muted += 1
            }
          },
        )
      })
      while starts == 0 {
        @async.sleep(5)
      }
      post_command(
        base + "/api/v1/speakers/restart/control",
        "{\"command\":\"mute\",\"mute\":true}",
        200,
      )
      while delivered < 4 {
        @async.sleep(5)
      }
      old.cancel()
      old.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        e => raise e
      }
      while delays.is_empty() {
        @async.sleep(5)
      }
      let next = @http.Server(listen, reuse_addr=true)
      let next_udp = @socket.UdpServer(addr)
      group.spawn_bg(no_wait=true, () => {
        defer next.close()
        defer next_udp.close()
        @server.serve(next, next_udp)
      })
      let report = player.wait()
      assert_eq(report.retries, 1)
      assert_eq(delays, [1000])
      assert_eq(starts, 2)
      assert_eq(muted, 20)
      assert_eq(delivered, 20)
      assert_eq(report.chunks, 20)
      assert_eq(report.frames, 19200L)
      assert_eq(report.bytes, 76800L)
      assert_true(report.udp_samples > 1 && report.ws_samples > 1)
    }
  })
}

///|
async test "an output callback timeout cannot be mistaken for a network outage" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  @async.with_timeout(4000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => @server.serve(http, udp))
      let mut tries = 0
      let result = Some(
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          limit=3,
          max_retries=3,
          on_retry=_ => tries += 1,
          on_pcm=(_, _) => @async.with_timeout(2, () => @async.sleep(100)),
        ),
      ) catch {
        @async.TimeoutError => None
        e => raise e
      }
      assert_true(result is None)
      assert_eq(tries, 0)
    }
  })
}
