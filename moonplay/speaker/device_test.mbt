///|
async test "a focus denial delays opening the sink and changing the source cannot steal focus" {
  let mut port = 0
  @async.with_timeout(7000, () => {
    @server.run(
      pcm=constant_clip("music", 0x11),
      clips={ "new-song": constant_clip("second", 0x22) },
      on_ready=a => port = a.http.port(),
      await_stop=() => {
        let base = "http://127.0.0.1:\{port}"
        let mut requested = 0
        let mut opened = 0
        let mut starts = 0
        let mut grant = false
        let mut delivered = 0
        let device : @speaker.Device = {
          name: "Desk",
          controller: false,
          pause_on_loss: false,
          poll: () => {
            if grant && opened == 0 {
              Some(Focus("full", 0.0))
            } else {
              None
            }
          },
          on_event: msg => {
            if msg.kind == "stream/start" && msg.payload.contains("player") {
              starts += 1
            }
          },
          on_data: _ => (),
        }
        @async.with_task_group() <| group => {
          group.spawn_bg(() => {
            while !(snapshot(base)
                  is {
                    "speakers": { "desk": { "available": false, .. }, .. },
                    ..
                  }) {
              @async.sleep(20)
            }
            ignore(
              group_request(
                base + "/api/v1/groups/default",
                Patch,
                { "source": { "kind": "pcm", "uri": "new-song" } },
                200,
                1,
              ),
            )
            // A same-format replacement only clears the stream. Force a
            // second stream/start while the external source is still active.
            let transport = base + "/api/v1/groups/default/control"
            ignore(
              group_request(transport, Post, { "command": "pause" }, 200, 2),
            )
            ignore(
              group_request(transport, Post, { "command": "play" }, 200, 3),
            )
            while starts < 2 {
              @async.sleep(10)
            }
            assert_eq(requested, 1)
            assert_eq(opened, 0)
            assert_eq(delivered, 0)
            grant = true
          })
          ignore(
            @speaker.receive(
              "127.0.0.1",
              port,
              client_id="desk",
              device~,
              request_focus=() => {
                requested += 1
                false
              },
              on_format=_ => {
                assert_true(grant)
                @async.sleep(20)
                opened += 1
              },
              bits=16,
              limit=6,
              continuous=true,
              on_pcm=(_, frame) => {
                assert_true(grant && opened == 1)
                assert_eq(frame.payload[0], 0x22)
                delivered += 1
              },
            ),
          )
        }
        assert_eq(delivered, 6)
        assert_eq(opened, 1)
      },
    )
  })
}

///|
async test "trusted device can pause its group on focus loss, release focus, and resume via media key" {
  let mut port = 0
  @async.with_timeout(6500, () => {
    @server.run(
      pcm=constant_clip("song", 0x22),
      on_ready=a => port = a.http.port(),
      await_stop=() => {
        let base = "http://127.0.0.1:\{port}"
        ignore(
          group_request(
            base + "/api/v1/security/trusted-devices",
            Post,
            { "client_id": "focus", "name": "Device", "trust_level": "native" },
            201,
            1,
          ),
        )
        let mut step = 0
        let mut packets = 0
        let mut focus_lost = false
        let mut paused = false
        let mut metadata = false
        let device : @speaker.Device = {
          name: "Device",
          controller: true,
          pause_on_loss: true,
          poll: () => {
            if step == 0 && packets > 1 {
              step = 1
              return Some(Focus("lost", 0.0))
            }
            if step == 1 && focus_lost && paused {
              step = 2
              return Some(Focus("full", 0.0))
            }
            if step == 2 {
              step = 3
              return Some(Media({ "command": "play" }))
            }
            None
          },
          on_event: msg => {
            if msg.payload is { "metadata": Object(_), .. } {
              metadata = true
            }
            if msg.payload is { "playback_state": "paused", .. } {
              paused = true
            }
          },
          on_data: _ => (),
        }
        @async.with_task_group() <| group => {
          group.spawn_bg(no_wait=true, () => {
            while !(snapshot(base)
                  is {
                    "speakers": { "focus": { "available": false, .. }, .. },
                    ..
                  }) {
              @async.sleep(10)
            }
            focus_lost = true
          })
          ignore(
            @speaker.receive(
              "127.0.0.1",
              port,
              device~,
              client_id="focus",
              limit=10,
              on_pcm=(_, _) => packets += 1,
            ),
          )
        }
        assert_true(focus_lost && paused && metadata && step == 3)
        assert_eq(packets, 10)
        assert_true(
          snapshot(base)
          is {
            "groups": { "default": { "playback_state": "playing", .. }, .. },
            ..
          },
        )
      },
    )
  })
}
