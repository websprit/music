///|
async test "outbound sender reaches an authenticated passive speaker after a rejected handshake" {
  @async.with_timeout(8500, () => {
    @async.with_task_group() <| group => {
      let mut speaker_port = 0
      let mut server_port = 0
      let mut done = false
      let mut chunks = 0
      group.spawn_bg(() => {
        let stats = @speaker.receive(
          "127.0.0.1",
          0,
          listen=true,
          client_id="passive",
          token="inbound",
          on_listening=addr => speaker_port = addr.port(),
          limit=12,
          bits=16,
          on_pcm=(_, frame) => {
            assert_true(frame.payload == Bytes::make(3840, 0x11))
            chunks += 1
          },
        )
        assert_eq(stats.chunks, 12)
        assert_true(stats.ws_samples > 0 && stats.udp_samples > 0)
        done = true
      })
      while speaker_port == 0 {
        @async.sleep(5)
      }
      let endpoint = "ws://127.0.0.1:\{speaker_port}/moonplay"
      let accepted = try {
        let ws = @websocket.connect(endpoint, headers={
          "Authorization": "Bearer wrong",
        })
        ws.close()
        true
      } catch {
        @websocket.HandshakeRejected(_, resp) if resp.code == 401 => false
        err => raise err
      }
      assert_false(accepted)
      @server.run(
        pcm=constant_clip("track", 0x11),
        outbound=[
          {
            client_id: "passive",
            host: "127.0.0.1",
            port: speaker_port,
            token: Some("inbound"),
          },
        ],
        on_ready=addr => server_port = addr.http.port(),
        await_stop=() => {
          while chunks == 0 {
            @async.sleep(5)
          }
          assert_true(
            snapshot("http://127.0.0.1:\{server_port}")
            is { "speakers": { "passive": _, .. }, .. },
          )
          while !done {
            @async.sleep(5)
          }
        },
      )
    }
  })
}

///|
async test "idle network handoff returns a local acknowledgement with no revision change" {
  let mut sent = false
  let mut ack = false
  let host : @server.LocalControl = {
    poll: () => {
      if sent {
        return None
      }
      sent = true
      Some(
        b"{\"id\":10,\"method\":\"POST\",\"path\":\"/api/v1/network/changed\"}",
      )
    },
    on_event: data => {
      if data
        is {
          "id": 10,
          "status": 200,
          "revision": 0,
          "body": { "reconnecting": 0, .. },
          ..
        } {
        ack = true
      }
    },
  }
  @async.with_timeout(2000, () => {
    @server.run(control=host, await_stop=() => {
      while !ack {
        @async.sleep(5)
      }
    })
  })
}

///|
async test "a running app adds and removes a speaker and starts library jobs without HTTP" {
  @async.with_timeout(8500, () => {
    @async.with_task_group() <| group => {
      let mut port = 0
      let mut received = 0
      let mut index = 0
      let replies : Array[Json] = []
      group.spawn_bg(no_wait=true, () => {
        ignore(
          @speaker.receive(
            "127.0.0.1",
            0,
            client_id="side",
            listen=true,
            token="pair-me",
            on_listening=addr => port = addr.port(),
            limit=0,
            bits=16,
            on_pcm=(_, frame) => {
              assert_true(frame.payload == Bytes::make(3840, 0x18))
              received += 1
            },
          ) catch {
            e => {
              if @async.is_being_cancelled() {
                raise e
              }
              return
            }
          },
        )
      })
      while port == 0 {
        @async.sleep(5)
      }
      let requests : Array[Json] = [
        { "method": "GET", "path": "/api/v1/security" },
        { "method": "POST", "path": "/api/v1/library/refresh" },
        { "method": "POST", "path": "/api/v1/library/loudness/scan" },
        {
          "method": "POST",
          "path": "/api/v1/speakers/connect",
          "body": {
            "client_id": "side",
            "host": "127.0.0.1",
            "port": Json(port),
            "token": "pair-me",
          },
        },
        { "method": "DELETE", "path": "/api/v1/speakers/side/connection" },
      ]
      let host : @server.LocalControl = {
        poll: () => {
          if index == requests.length() || (index == 4 && received < 4) {
            return None
          }
          let next = requests[index]
          index += 1
          Some(@utf8.encode(next.stringify()))
        },
        on_event: reply => {
          if reply is { "type": "reply", .. } {
            replies.push(reply)
          }
        },
      }
      @server.run(
        pcm=constant_clip("track", 0x18),
        control=host,
        control_token="app-token",
        await_stop=() => {
          while replies.length() < 5 {
            @async.sleep(5)
          }
          assert_true(
            replies
            is [
              {
                "status": 200,
                "body": { "device_token_required": True, .. },
                ..
              },
              { "status": 200, .. },
              { "status": 202, .. },
              { "status": 202, .. },
              { "status": 204, .. },
            ],
          )
          assert_false(Json(replies).stringify().contains("pair-me"))
          assert_true(received >= 4)
        },
      )
    }
  })
}
