///|
async test "app provides PCM without files, seeks, stops and reuses both assigned ports" {
  let mut http_port = 0
  let mut udp_port = 0
  let mut ready = 0
  let mut reads = 0
  let clip : @server.PcmSource = {
    id: "local-asset-9",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
    frames: 96000L,
    read_at: (first, count) => {
      reads += 1
      guard first >= 48000L && first + count.to_int64() <= 96000L else {
        fail("wrong cursor")
      }
      Bytes::make(count * 4, 0x31)
    },
  }
  @async.with_timeout(7000, () => {
    for i in 0..<3 {
      @server.run(
        port=http_port,
        udp_port~,
        pcm=clip,
        on_ready=addr => {
          if i == 0 {
            http_port = addr.http.port()
            udp_port = addr.udp.port()
          }
          assert_eq(addr.http.port(), http_port)
          assert_eq(addr.udp.port(), udp_port)
          ready += 1
        },
        await_stop=() => {
          let url = "http://127.0.0.1:\{http_port}"
          assert_true(
            snapshot(url)
            is {
              "groups": {
                "default": { "source": { "kind": "pcm", "uri": "app", .. }, .. },
                ..
              },
              ..
            },
          )
          post_command(
            url + "/api/v1/groups/default/control",
            "{\"command\":\"seek\",\"position_ms\":1000}",
            200,
          )
          let result = @speaker.receive(
            "127.0.0.1",
            http_port,
            client_id="app-audio",
            limit=4,
            bits=16,
            on_pcm=(_, frame) => {
              assert_eq(frame.payload.to_owned(), Bytes::make(3840, 0x31))
            },
          )
          assert_eq(result.chunks, 4)
          assert_true(result.udp_samples > 0)
        },
      )
    }
  })
  assert_eq(ready, 3)
  assert_true(reads >= 12)
}

///|
async test "stop during a pending host read, cancel all sessions and rebind on a new address" {
  let dir = @fs.tmpdir(prefix="moonplay-lifecycle")
  defer @fs.rmdir(dir, recursive=true)
  let state_path = dir + "/rooms.json"
  let mut port = 0
  let mut udp_port = 0
  let mut reading = false
  let mut ended = false
  let clip : @server.PcmSource = {
    id: "network-test",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
    frames: 96000L,
    read_at: (_, _) => {
      reading = true
      defer {
        ended = true
      }
      @async.sleep(30000)
      fail("read was never cancelled")
    },
  }
  @async.with_timeout(5000, () => {
    @async.with_task_group() <| group => {
      let first = group.spawn(() => {
        @server.run(
          state_path~,
          pcm=clip,
          on_ready=addr => {
            port = addr.http.port()
            udp_port = addr.udp.port()
          },
          await_stop=() => {
            while !reading {
              @async.sleep(5)
            }
          },
        )
      })
      while port == 0 {
        @async.sleep(5)
      }
      let receiver = group.spawn(() => {
        let result = Some(
          @speaker.receive(
            "127.0.0.1",
            port,
            client_id="pending",
            limit=4,
            max_retries=0,
            on_pcm=(_, _) => fail("no clip available"),
          ),
        ) catch {
          _ => None
        }
        assert_true(result is None)
      })
      first.wait()
      assert_true(ended)
      receiver.wait()
      // Change the bound interface family without any external traffic.
      for bind_ip in ["::1", "127.0.0.1"] {
        let mut ready = false
        @server.run(
          bind_ip~,
          port~,
          udp_port~,
          state_path~,
          pcm=clip,
          on_ready=addr => {
            assert_eq(addr.http.port(), port)
            assert_eq(addr.udp.port(), udp_port)
            assert_eq(addr.http.is_ipv6(), bind_ip == "::1")
            ready = true
          },
          await_stop=() => {
            assert_true(ready)
            @async.sleep(1)
          },
        )
      }
    }
  })
}

///|
async test "application callbacks get the failure and ports close even when startup is rejected" {
  let mut port = 0
  let mut udp_port = 0
  let result = Some(
    @server.run(on_ready=addr => {
      port = addr.http.port()
      udp_port = addr.udp.port()
      fail("host cancelled startup")
    }),
  ) catch {
    _ => None
  }
  assert_true(result is None && port > 0 && udp_port > 0)
  @server.run(port~, udp_port~, await_stop=() => @async.sleep(1))
}

///|
/// Exercise what an existing receiver sees, independently of the local CLI
/// and of any discovery advertisement. No file or environment is required.
async test "an app controls its public identity and the endpoint advertises the actual clock port" {
  let mut tcp = 0
  let mut udp = 0
  @async.with_timeout(4000, () => {
    @server.run(
      server_id="player-7",
      name="我的手机 🎵",
      control_token="control-only",
      device_token="speaker-only",
      on_ready=addr => {
        tcp = addr.http.port()
        udp = addr.udp.port()
      },
      await_stop=() => {
        let ws = @websocket.connect("ws://127.0.0.1:\{tcp}/moonplay", headers={
          "Authorization": "Bearer speaker-only",
        })
        defer ws.close()
        let hello : @core.Message = {
          kind: "client/hello",
          payload: {
            "client_id": "room-speaker",
            "name": "Kitchen",
            "version": 1,
            "supported_roles": ["player@v1"],
            "player@v1_support": {
              "supported_formats": [
                {
                  "codec": "pcm",
                  "sample_rate": 48000,
                  "channels": 2,
                  "bit_depth": 16,
                },
              ],
            },
          },
        }
        ws.send_text(hello.encode())
        guard @transport.receive(ws) is Control(message) else {
          fail("missing sender identity")
        }
        assert_eq(message.kind, "server/hello")
        assert_true(
          message.payload
          is { "server_id": "player-7", "name": "我的手机 🎵", .. },
        )
        assert_eq(message.payload.get("udp_sync_port"), Some(Json(udp)))
        assert_false(message.encode().contains("control-only"))
        assert_false(message.encode().contains("speaker-only"))
      },
    )
  })
}

///|
async test "app playback and both clocks work over IPv6 loopback" {
  let mut tcp = 0
  @async.with_timeout(5000, () => {
    @server.run(
      bind_ip="::1",
      test_tone=true,
      on_ready=addr => tcp = addr.http.port(),
      await_stop=() => {
        for host in ["[::1]", "::1"] {
          let report = @speaker.receive(
            host,
            tcp,
            client_id="ipv6-" + host,
            bits=16,
            limit=6,
            on_pcm=(_, frame) => assert_eq(frame.payload.length(), 3840),
          )
          assert_eq(report.frames, 5760L)
          assert_true(report.ws_samples > 0 && report.udp_samples > 0)
        }
      },
    )
  })
}
