///|
async test "public identity persists independently of the music and invalid identity files are never replaced" {
  let dir = @fs.tmpdir(prefix="moonplay-public-id")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/sender.json"
  let id = stable_id(path)
  assert_eq(id.length(), 43)
  assert_eq(stable_id(path), id)
  assert_true(stable_id(dir + "/other") != id)
  @fs.write_file(path, "unrelated")
  assert_true((Some(stable_id(path)) catch { _ => None }) is None)
  assert_eq(@fs.read_file(path).text(), "unrelated")
}

///|
async test "only authorized devices can enter a restricted session, permissions persist and can be downgraded" {
  let dir = @fs.tmpdir(prefix="moonplay-trust")
  defer @fs.rmdir(dir, recursive=true)
  let id = stable_id(dir + "/id")
  let mut port = 0
  let request : @core.Message = {
    kind: "client/hello",
    payload: {
      "client_id": "desk",
      "version": 1,
      "name": "Desk",
      "supported_roles": ["metadata@v1", "controller@v1"],
    },
  }
  async fn join() -> (@websocket.Conn, @core.Message) {
    let ws = @websocket.connect("ws://127.0.0.1:\{port}/moonplay")
    errdefer ws.close()
    ws.send_text(request.encode())
    guard @transport.receive(ws) is Control(msg) else {
      fail("expected hello or error")
    }
    (ws, msg)
  }
  async fn grant(spec : Json) -> Int32 {
    let url = "http://127.0.0.1:\{port}/api/v1/security/trusted-devices"
    @http.post(url, spec.stringify(), headers={
      "Content-Type": "application/json",
    }).0.code
  }
  @async.with_timeout(8000, () => {
    for pass in 0..<2 {
      run(
        require_trusted_device=true,
        identity_path=dir + "/id",
        state_path=dir + "/rooms",
        on_ready=a => port = a.http.port(),
        await_stop=() => {
          let root = "http://127.0.0.1:\{port}/api/v1/security"
          if pass == 0 {
            let (denied, err) = join()
            denied.close()
            assert_true(err.payload is { "code": "untrusted_device", .. })
            assert_eq(
              grant({ "client_id": "desk", "trust_level": "typo" }),
              400,
            )
            assert_eq(grant({ "client_id": "desk" }), 201)
            let (ws, msg) = join()
            defer ws.close()
            assert_true(
              msg.payload
              is { "active_roles": ["controller@v1", "metadata@v1"], .. },
            )
            assert_eq(
              grant({ "client_id": "desk", "trust_level": "player_only" }),
              201,
            )
            while true {
              let frame = Some(@transport.receive(ws)) catch {
                e => if @async.is_being_cancelled() { raise e } else { None }
              }
              if frame is None {
                break
              }
            }
          }
          let (observer, msg) = join()
          defer observer.close()
          assert_true(
            msg.payload
            is {
              "server_id": String(actual),
              "active_roles": ["metadata@v1"],
              ..
            } &&
            actual == id,
          )
          let config = @http.get(root).1.json()
          assert_true(
            config
            is {
              "require_trusted_device": true,
              "trusted_devices": [
                {
                  "client_id": "desk",
                  "name": "desk",
                  "trust_level": "player-only",
                  ..
                },
              ],
              ..
            },
          )
          if pass == 1 {
            assert_eq(
              @http.request(
                root + "/trusted-devices/desk",
                Delete,
                Map([]),
                b"",
              ).0.code,
              204,
            )
            let (denied, err) = join()
            denied.close()
            assert_true(err.payload is { "code": "untrusted_device", .. })
          }
        },
      )
    }
  })
}
