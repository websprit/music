///|
async test "an offline device suspends streaming, persists its sender and resumes with fresh clocks" {
  let folder = @fs.tmpdir(prefix="moonplay-network-")
  defer @fs.rmdir(folder, recursive=true)
  let path = folder + "/speaker.json"
  let mut port = 0
  @async.with_timeout(7500, () => {
    @server.run(
      server_id="my-app",
      pcm=constant_clip("song", 0x23),
      device_token="network-ticket",
      on_ready=a => port = a.http.port(),
      await_stop=() => {
        let mut online = -1
        let mut packets = 0
        let mut starts = 0
        @async.with_task_group() <| group => {
          let task = group.spawn(() => {
            @speaker.receive(
              "127.0.0.1",
              port,
              client_id="portable",
              token="network-ticket",
              network_generation=() => online,
              state_path=path,
              max_retries=0,
              limit=20,
              on_format=_ => starts += 1,
              on_pcm=(_, _) => packets += 1,
            )
          })
          @async.sleep(100)
          assert_eq(starts, 0)
          online = 1
          while packets < 4 {
            @async.sleep(10)
          }
          online = -1
          @async.sleep(180)
          let stopped = packets
          assert_true(stopped < 20)
          @async.sleep(100)
          assert_eq(packets, stopped)
          let saved = @fs.read_file(path).text()
          assert_false(saved.contains("network-ticket"))
          assert_true(@json.parse(saved) is { "server_id": "my-app", .. })
          online = 2
          let report = task.wait()
          assert_eq(report.chunks, 20)
          assert_eq(report.retries, 0)
          assert_eq(starts, 2)
          assert_true(report.udp_samples > 0 && report.ws_samples > 0)
        }
      },
    )
  })
}

///|
async test "network generation change cancels backoff and discards stale retry budget" {
  let mut port = 0
  let mut generation = 0
  let mut retries = 0
  let mut observed = 0L
  let mut start = 0L
  let mut server_port = 0
  let reserved = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  port = reserved.addr.port()
  reserved.close()
  @async.with_timeout(5000, () => {
    @async.with_task_group() <| group => {
      let worker = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          port,
          client_id="roaming",
          limit=4,
          max_retries=1,
          network_generation=() => generation,
          on_retry=_ => retries += 1,
          on_format=_ => observed = @async.now(),
          on_pcm=(_, _) => (),
        )
      })
      while retries == 0 {
        @async.sleep(10)
      }
      @server.run(
        port~,
        test_tone=true,
        on_ready=a => {
          server_port = a.http.port()
          start = @async.now()
          generation += 1
        },
        await_stop=() => assert_eq(worker.wait().chunks, 4),
      )
      assert_eq(port, server_port)
      assert_eq(retries, 1)
      assert_true(observed >= start && observed - start < 900L)
    }
  })
}
