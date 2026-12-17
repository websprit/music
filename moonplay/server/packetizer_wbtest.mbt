///|
async test "a second of fractional-rate live and seekable PCM uses every input frame exactly once" {
  for rate in [8001, 11025, 12347, 47999, 96001, 383999] {
    let bytes = Bytes::makei(rate * 2, i => (i * 31).to_byte())
    let m = Multiroom::new(None, @transport.now_us())
    let live = LiveInput::new({ "sample_rate": Json(rate), "channels": 1 })
    m.default_room.select({ ..Track::initial(None), live: Some(live), })
    assert_eq(m.default_room.rate, 48000)
    assert_eq(m.accept_live("default", Some(live.serial), bytes).0, 200)
    let mut pos = 0
    let src = Source::from_pcm({
      id: "test",
      sample_rate: rate,
      channels: 1,
      bit_depth: 16,
      frames: rate.to_int64(),
      read_at: (offset, count) => {
        assert_eq(offset, pos.to_int64())
        pos += count
        bytes[offset.to_int() * 2:pos * 2].to_owned()
      },
    })
    assert_eq(src.frames, 48000L)
    let read = (src.reader)()
    let lane = Resampler::new(rate, 48000, 2)
    let expected = lane.process(
      Array::makei(rate * 2, i => pcm_sample(bytes, (i / 2 + 1) * 2, 2, false)),
    )
    for i in 0..<50 {
      let data = live.chunk()
      assert_eq(data.length(), 1920)
      assert_true(data == read(i.to_int64() * 960L))
      assert_true(data[:] == expected[i * 1920:(i + 1) * 1920])
    }
    assert_eq(pos, rate)
    assert_eq(live.buffered, 0)
    assert_eq(live.underruns, 0)
    pos = rate * 137 / 48000
    let after_seek = read(137L)
    assert_true(after_seek[400:] == expected[674:2194])
    live.flush()
    assert_eq(
      m.accept_live("default", Some(live.serial), Bytes::make(rate * 2, 0)).0,
      200,
    )
    assert_true(live.chunk().iter().all(x => x == 0))
  }
}

///|
async test "11025 Hz WAV preserves duration and both independent read cursors" {
  let dir = @fs.tmpdir(prefix="moonplay-11025")
  defer @fs.rmdir(dir, recursive=true)
  let format : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 11025,
    bit_depth: 16,
    channels: 1,
  }
  let path = dir + "/mono.wav"
  @fs.write_file(
    path,
    format.wav_header(22050L) + Bytes::makei(22050, i => i.to_byte()),
  )
  let source = Source::open(path)
  defer source.close()
  assert_eq(source.frames, 48000L)
  let a = (source.reader)()
  let b = (source.reader)()
  let first = a(0L)
  let second = a(960L)
  assert_true(first != second)
  assert_true(b(0L) == first)
  assert_true(b(960L) == second)
  assert_true(a(48000L) == first)
}
