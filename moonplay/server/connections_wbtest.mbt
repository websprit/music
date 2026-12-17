///|
async test "pending client hellos have a separate cap, control remains available and a disconnect frees a slot" {
  let mut port = 0
  @async.with_timeout(12000, () => {
    run(on_ready=addr => port = addr.http.port(), await_stop=() => {
      let root = "http://127.0.0.1:\{port}"
      let endpoint = "ws://127.0.0.1:\{port}/moonplay"
      let sockets : Array[@websocket.Conn] = []
      defer (for ws in sockets {
        ws.close()
      })
      for _ in 0..<64 {
        sockets.push(@websocket.connect(endpoint))
      }
      async fn diagnostics() -> Json {
        @http.get(root + "/api/v1/diagnostics").1.json()
      }
      while !(diagnostics() is { "pending_handshakes": 64, .. }) {
        @async.sleep(5)
      }
      let accepted = try {
        let extra = @websocket.connect(endpoint)
        extra.close()
        true
      } catch {
        @websocket.HandshakeRejected(_, resp) if resp.code == 503 => false
        err => raise err
      }
      assert_false(accepted)
      let client = @http.Client(root)
      defer client.close()
      for path in ["/healthz", "/api/v1/snapshot", "/api/v1/diagnostics"] {
        assert_eq(client.get(path).code, 200)
        assert_true(client.read_all().json() is { "revision": 0, .. })
      }
      sockets.pop().unwrap().close()
      while !(diagnostics() is { "pending_handshakes": 63, .. }) {
        @async.sleep(5)
      }
      let extra = @websocket.connect(endpoint)
      extra.close()
    })
  })
}
