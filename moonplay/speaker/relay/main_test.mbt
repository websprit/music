///|
async test "master relay waits for the pair, separates channels and drains both on the same PTS" {
  @async.with_timeout(8000, () => {
    @async.with_task_group() <| group => {
      let mut count = 0
      let mut port = 0
      let pts : Array[Array[Int64]] = [[], []]
      let feed = group.spawn(() => {
        @relay.run(
          () => {
            if count == 25 {
              return None
            }
            count += 1
            Some(Bytes::makei(3840, i => if i % 4 < 2 { 0x31 } else { 0x24 }))
          },
          pair=("east", "west"),
          device_token="link",
          on_ready=a => port = a.http.port(),
        )
      })
      while port == 0 {
        @async.sleep(5)
      }
      for index, key in ["east", "west"] {
        group.spawn_bg(() => {
          if index == 1 {
            @async.sleep(200)
            assert_eq(count, 0)
          }
          let report = @speaker.receive(
            "127.0.0.1",
            port,
            client_id=key,
            token="link",
            limit=25,
            bits=16,
            codec=if index == 0 { "pcm" } else { "flac" },
            on_pcm=(fmt, frame) => {
              assert_eq(fmt.sample_rate, 48000)
              assert_true(
                frame.payload ==
                Bytes::make(3840, if index == 0 { 0x31 } else { 0x24 }),
              )
              pts[index].push(frame.timestamp_us)
            },
          )
          assert_eq(report.chunks, 25)
          assert_eq(report.dropped, 0)
        })
      }
      let result = feed.wait()
      assert_eq(pts[0].length(), 25)
      assert_eq(pts[0], pts[1])
      assert_true(
        result is { "received_frames": 24000, "dropped_frames": 0, .. },
      )
    }
  })
}
