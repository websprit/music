///|
test "optional libopus round trip and invalid packet boundaries" {
  assert_true(@opus.Encoder::new(bitrate=5999) is None)
  guard @opus.Encoder::new() is Some(encoder) else {
    assert_true(@opus.Decoder::new() is None)
    return
  }
  let decoder = @opus.Decoder::new().unwrap()
  assert_eq(encoder.delay_us, 6500L)
  let input = Bytes::makei(3840, i => {
    if i % 2 == 0 {
      b'\x00'
    } else if i % 400 < 200 {
      b'\x10'
    } else {
      b'\xf0'
    }
  })
  let encoded = encoder.encode(input)
  assert_true(encoded.length() < input.length())
  let pcm = decoder.decode(encoded)
  assert_eq(pcm.length(), 3840)
  assert_false(pcm == Bytes::make(3840, 0))
  assert_true((Some(encoder.encode(b"")) catch { _ => None }) is None)
  assert_true((Some(decoder.decode(b"")) catch { _ => None }) is None)
  assert_true((Some(decoder.decode(b"\xff")) catch { _ => None }) is None)
  assert_true(
    (Some(decoder.decode(Bytes::make(4001, 0))) catch { _ => None }) is None,
  )
}
