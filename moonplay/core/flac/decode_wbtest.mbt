///|
/// Recompute the frame checksum to reach the bit reader, rather than only
/// exercising rejection at the first CRC check.
test "malformed FLAC subframes with valid frame checksum fail cleanly" {
  let stream = Stream::new({
    codec: "pcm",
    sample_rate: 48000,
    bit_depth: 16,
    channels: 2,
  })
  let frame = stream.encode(Bytes::make(960 * 4, 0), 0)
  let header = frame[:frame.length() - 8].to_owned()
  for
    damaged in [
      b"\xff\x00\x00\x00\x00\x00", // reserved subframe
       b"\x02\x00\x00\x00\x00\x00", // truncated verbatim
       b"\x10\x80\x00\x00\x00\x00", // unknown residual method
       b"\x10\x03\xc0\x00\x00\x00", // Rice escape
       b"\x10\x00\x00\x00\x00\x00", // no end of unary residual
       b"\x00\x00\x00\x00\x00\x00\x00", // extra payload
    ] {
    let body = header + damaged
    let check = crc16(body)
    let wire = body + Bytes::makei(2, i => (check >> ((1 - i) * 8)).to_byte())
    assert_true((Some(stream.decode(wire)) catch { _ => None }) is None)
  }
}
