///|
/// Compare callbacks using the same host's monotonic clock. This validates
/// scheduling, not the analog latency or accuracy of a particular sound card.
async test "fixed latency and live acoustic calibration advance only the selected speaker" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let base = "http://\{http.addr}"
  let advanced : Map[Int64, Int64] = Map([])
  let regular : Map[Int64, Int64] = Map([])
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => @server.serve(http, udp))
      let a = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="calibrated",
          limit=30,
          audio_latency_us=700000,
          on_pcm=(_, frame) => {
            advanced[frame.timestamp_us] = @transport.now_us()
          },
        )
      })
      while !(snapshot(base)
            is {
              "speakers": {
                "calibrated": { "audio_latency_us": 700000, .. },
                ..
              },
              ..
            }) {
        @async.sleep(5)
      }
      let b = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="normal",
          limit=30,
          on_pcm=(_, frame) => regular[frame.timestamp_us] = @transport.now_us(),
        )
      })
      post_command(
        base + "/api/v1/speakers/calibrated/control",
        "{\"command\":\"set_acoustic_delay\",\"acoustic_delay_us\":60000}",
        200,
      )
      while !(snapshot(base)
            is {
              "speakers": {
                "calibrated": {
                  "acoustic_delay_us": 60000,
                  "audio_latency_us": 700000,
                  ..
                },
                ..
              },
              ..
            }) {
        @async.sleep(5)
      }
      let ar = a.wait()
      let br = b.wait()
      for (name, stats) in [("calibrated", ar), ("normal", br)] {
        guard stats.dropped == 0 else {
          fail(
            "\{name} dropped \{stats.dropped}, late \{stats.late}, max late \{stats.max_late_us} us, reordered \{stats.out_of_order}, overrun \{stats.queue_overruns}, no clock \{stats.no_clock}, first PTS \{stats.first_pts_us}, last PTS \{stats.last_pts_us}",
          )
        }
      }
      assert_eq(br.last_pts_us - br.first_pts_us, 580000L)
      let mut compared = 0
      let mut total = 0L
      for pts, when in regular {
        if advanced.get(pts) is Some(earlier) {
          total += when - earlier
          compared += 1
        }
      }
      assert_true(compared > 10)
      assert_true((total / compared.to_int64() - 760000L).abs() < 10000L)
    }
  })
}
