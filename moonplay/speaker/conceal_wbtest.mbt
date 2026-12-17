///|
test "short Opus gaps are concealed but longer discontinuities are never invented" {
  guard @opus.Encoder::new() is Some(enc) else { return }
  let p = Player::new()
  p.decoder = @opus.Decoder::new()
  p.format = Some({ ..@core.opus_format(), codec: "pcm", })
  for at in [20000L, 60000L, 120000L, 220000L] {
    p.enqueue({
      kind: 4,
      timestamp_us: at,
      payload: enc.encode(Bytes::make(3840, 0x07))[:],
    })
  }
  assert_eq(p.concealed, 3)
  for n in [1, 2, 3, 4, 5, 6, 11] {
    let chunk = p.queue.try_get().unwrap().unwrap()
    assert_eq(chunk.frame.timestamp_us, 20000L * n.to_int64())
    assert_eq(chunk.frames, 960)
  }
}
