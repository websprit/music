///|
async test "32 kHz playback negotiates mono and duplicates its average on both output channels" {
  let clip : @server.PcmSource = {
    id: "stereo",
    sample_rate: 32000,
    bit_depth: 16,
    channels: 2,
    frames: 64000L,
    read_at: (_, n) => {
      Bytes::makei(n * 4, i => if i % 4 < 2 { 0x11 } else { 0x33 })
    },
  }
  let mut port = 0
  @async.with_timeout(6800, () => {
    @server.run(pcm=clip, on_ready=a => port = a.http.port(), await_stop=() => {
      for bits in [16, 24] {
        let expected = Bytes::makei(640 * 2 * (bits / 8), i => {
          if bits == 24 && i % 3 == 0 {
            0
          } else {
            0x22
          }
        })
        let report = @speaker.receive(
          "127.0.0.1",
          port,
          client_id="mono-\{bits}",
          mono=true,
          limit=10,
          bits~,
          keep_late=true,
          on_pcm=(fmt, f) => {
            assert_eq(fmt.sample_rate, 32000)
            assert_eq(fmt.channels, 2)
            assert_true(f.payload == expected[:])
          },
        )
        assert_eq(report.chunks, 10)
        assert_eq(report.frames, 6400L)
      }
      let flac = @speaker.receive(
        "127.0.0.1",
        port,
        client_id="flac-32",
        codec="flac",
        bits=16,
        limit=10,
        keep_late=true,
        on_pcm=(fmt, f) => {
          assert_eq(fmt.sample_rate, 32000)
          assert_true(f.payload == (clip.read_at)(0L, 640)[:])
        },
      )
      assert_eq(flac.frames, 6400L)
    })
  })
}
