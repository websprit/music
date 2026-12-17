///|
/// Exercise the transmitted probe itself. Put decoded PCM from two real
/// loopback connections on a synthetic microphone timeline with a known
/// extra path length for the second output. No microphone is accessed.
async test "two received probes measure an 18 ms path offset and apply once" {
  let mut port = 0
  @async.with_timeout(14000, () => {
    @server.run(on_ready=addr => port = addr.http.port(), await_stop=() => {
      let base = "http://127.0.0.1:\{port}"
      let url = base + "/api/v1/groups/default/calibration/"
      @async.with_task_group() <| group => {
        let chunks : Array[Array[(@core.AudioFormat, @core.Frame)]] = [[], []]
        for index, key in ["a", "b"] {
          group.spawn_bg(no_wait=true, () => {
            ignore(
              @speaker.receive(
                "127.0.0.1",
                port,
                bits=16,
                client_id=key,
                keep_late=true,
                on_pcm=(format, frame) => chunks[index].push((format, frame)),
              ),
            )
          })
        }
        while !(snapshot(base)
              is {
                "speakers": {
                  "a": { "online": true, .. },
                  "b": { "online": true, .. },
                  ..
                },
                ..
              }) {
          @async.sleep(20)
        }
        @async.sleep(100)
        guard group_request(url + "start", Post, {}, 200, 1)
          is { "session_id": String(token), .. } else {
          fail("calibration did not start")
        }
        while !(snapshot(base)
              is {
                "groups": { "default": { "calibrating": false, .. }, .. },
                ..
              }) {
          @async.sleep(40)
        }
        let mic = Array::make(48000 * 5, 0)
        guard chunks[0].get(0) is Some((_, start)) else { fail("no packets") }
        for index, lane in chunks {
          assert_true(lane.length() >= 190)
          let mut energy = 0
          for (fmt, frame) in lane {
            assert_eq(fmt.sample_rate, 48000)
            let pos = 28800 +
              index * 864 +
              ((frame.timestamp_us - start.timestamp_us) * 48L / 1000L).to_int()
            for i in 0..<960 {
              let sample = (
                  frame.payload[i * 4].to_int() |
                  (frame.payload[i * 4 + 1].to_int() << 8)
                ) <<
                16 >>
                16
              mic[pos + i] += sample
              energy += sample.abs()
            }
          }
          assert_true(energy > 100000)
        }
        let mono : @core.AudioFormat = {
          codec: "pcm",
          channels: 1,
          sample_rate: 48000,
          bit_depth: 16,
        }
        let wav = @buffer.Buffer()
        wav.write_bytesview(mono.wav_header(mic.length().to_int64() * 2L))
        for sample in mic {
          wav.write_byte(sample.to_byte())
          wav.write_byte((sample >> 8).to_byte())
        }
        let report = group_request(
          url + "analyze",
          Post,
          {
            "session_id": Json(token),
            "audio_base64": Json(@base64.encode(wav.to_bytes())),
          },
          200,
          2,
        )
        guard report
          is {
            "quality_passed": true,
            "speakers": [_, { "measured_offset_us": Number(offset, ..), .. }],
            ..
          } else {
          fail(report.stringify())
        }
        assert_true((offset - 18000.0).abs() < 30.0)
        ignore(
          group_request(
            url + "apply",
            Post,
            { "session_id": Json(token) },
            200,
            3,
          ),
        )
        ignore(
          group_request(
            url + "apply",
            Post,
            { "session_id": Json(token) },
            409,
            3,
          ),
        )
        while !(snapshot(base)
              is {
                "speakers": {
                  "b": { "acoustic_delay_us": Number(us, ..), .. },
                  ..
                },
                ..
              } &&
              (us - 18000.0).abs() < 30.0) {
          @async.sleep(20)
        }
        group.return_immediately(())
      }
    })
  })
}
