///|
/// The original server records a normal completed dial only when the client
/// sends a non-empty goodbye reason before the WebSocket Close control frame.
async test "a completed session sends client/goodbye shutdown before WebSocket Close" {
  let addr = @socket.Addr::parse("127.0.0.1:0")
  let http = @http.Server(addr)
  defer http.close()
  @async.with_timeout(3000, () => {
    @async.with_task_group() <| group => {
      let client = group.spawn(() => {
        @speaker.receive(
          "127.0.0.1",
          http.addr.port(),
          client_id="done",
          limit=0,
          continuous=false,
          on_pcm=(_, _) => fail("unexpected PCM"),
        )
      })
      let (conn, _) = http.accept()
      defer conn.close()
      let req = conn.read_request()
      assert_eq(req.path, "/moonplay")
      let ws = @websocket.from_http_server(req, conn)
      defer ws.close()
      assert_true(
        @transport.receive(ws) is Control({ kind: "client/hello", .. }),
      )
      let hello : @core.Message = {
        kind: "server/hello",
        payload: {
          "version": 1,
          "active_roles": ["player@v1"],
          "name": "Test",
          "server_id": "test",
          "connection_reason": "playback",
        },
      }
      ws.send_text(hello.encode())
      assert_true(
        @transport.receive(ws) is Control({ kind: "client/state", .. }),
      )
      let end : @core.Message = {
        kind: "stream/end",
        payload: { "roles": ["player"] },
      }
      ws.send_text(end.encode())
      for ;; {
        guard @transport.receive(ws) is Control(msg) else {
          fail("expected control")
        }
        if msg.kind == "client/goodbye" {
          assert_true(msg.payload is { "reason": "shutdown", .. })
          break
        }
        assert_true(msg.kind == "client/time" || msg.kind == "client/state")
      }
      let closed = try {
        ignore(@transport.receive(ws))
        false
      } catch {
        @websocket.ConnectionClosed(Normal, _) => true
        err => raise err
      }
      assert_true(closed)
      let report = client.wait()
      assert_eq(report.chunks, 0)
      assert_eq(report.retries, 0)
    }
  })
}
