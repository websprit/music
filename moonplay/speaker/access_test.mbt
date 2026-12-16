///|
async test "controls require the control token and WebSocket uses its own device token" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  let udp = @socket.UdpServer(addr)
  defer udp.close()
  let base = "http://\{http.addr}"
  @async.with_timeout(6000, () => {
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true, () => {
        @server.serve(http, udp, control_token="control", device_token="device")
      })
      let (health, _) = @http.get(base + "/healthz")
      assert_eq(health.code, 200)
      let url = base + "/api/v1/snapshot"
      let (unauthorized, _) = @http.get(url)
      assert_eq(unauthorized.code, 401)
      let (wrong, _) = @http.get(url, headers={
        "Authorization": "Bearer device",
      })
      assert_eq(wrong.code, 401)
      let (foreign, _) = @http.get(url, headers={
        "Authorization": "Bearer control",
        "Origin": "https://unused.invalid",
      })
      assert_eq(foreign.code, 403)
      let (ok, _) = @http.get(url, headers={ "Authorization": "Bearer control" })
      assert_eq(ok.code, 200)
      let (write, _) = @http.post(
        base + "/api/v1/groups/default/control",
        "{\"command\":\"pause\"}",
        headers={
          "Content-Type": "application/json",
          "Authorization": "Bearer device",
        },
      )
      assert_eq(write.code, 401)
      for token in [None, Some("control")] {
        let mut retries = 0
        let report = Some(
          @speaker.receive(
            "127.0.0.1",
            http.addr.port(),
            limit=1,
            token?,
            max_retries=3,
            on_retry=_ => retries += 1,
            on_pcm=(_, _) => (),
          ),
        ) catch {
          err => {
            if @async.is_being_cancelled() {
              raise err
            }
            assert_true(err.to_string().contains("401"))
            None
          }
        }
        assert_true(report is None)
        assert_eq(retries, 0)
      }
      let report = @speaker.receive(
        "127.0.0.1",
        http.addr.port(),
        limit=10,
        token="device",
        codec="flac",
        on_pcm=(fmt, frame) => {
          assert_eq(fmt.bit_depth, 24)
          assert_eq(frame.payload.length(), 5760)
        },
      )
      assert_eq(report.chunks, 10)
      assert_true(report.udp_samples > 0)
    }
  })
}
