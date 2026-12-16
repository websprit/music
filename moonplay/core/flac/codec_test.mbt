///|
fn stream(rate : Int32, bits : Int32) -> @flac.Stream raise {
  @flac.Stream::new({
    codec: "pcm",
    sample_rate: rate,
    channels: 2,
    bit_depth: bits,
  })
}

///|
test "live header, constant stereo and empty/short input" {
  let enc = stream(48000, 24)
  assert_eq(
    enc.header(),
    b"fLaC\x80\x00\x00\x22\x03\xc0\x03\xc0" +
    Bytes::make(6, 0) +
    b"\x0b\xb8\x03\x70" +
    Bytes::make(20, 0),
  )
  enc.check_header(enc.codec_header())
  assert_true(
    (Some(enc.check_header(stream(48000, 16).codec_header())) catch {
      _ => None
    })
    is None,
  )
  let input = Bytes::make(5760, 0)
  let frame = enc.encode(input, 0)
  assert_eq(frame.length(), 18)
  assert_eq(enc.decode(frame), input)
  for size in [0, 6, 15 * 6, 961 * 6] {
    assert_true(
      (Some(enc.encode(Bytes::make(size, 0), 0)) catch { _ => None }) is None,
    )
  }
}

///|
test "all stereo rates and sample depths preserve noise and extreme sample values" {
  let mut seed = 23U
  for rate in [44100, 48000, 88200, 96000, 192000] {
    for bits in [16, 24] {
      let enc = stream(rate, bits)
      let size = rate / 50 * 2 * (bits / 8)
      let raw = Bytes::makei(size, _ => {
        seed = seed * 1664525U + 1013904223U
        (seed >> 24).to_byte()
      })
      let frame = enc.encode(raw, 100000)
      assert_true(frame.length() <= size + 18)
      assert_eq(enc.decode(frame), raw)
      let edge = Bytes::makei(size, i => {
        if i % (bits / 8) == bits / 8 - 1 {
          b'\x80'
        } else {
          b'\xff'
        }
      })
      assert_eq(enc.decode(enc.encode(edge, 32)), edge)
    }
  }
}

///|
test "fixed prediction, partial frames, frame number boundaries and damaged packets" {
  let enc = stream(44100, 16)
  for count in [16, 192, 237, 256, 576, 882] {
    let raw = Bytes::makei(count * 4, i => {
      let v = if i % 4 < 2 { i / 4 * 8 - 2000 } else { 700 - i / 4 }
      (v >> (i % 2 * 8)).to_byte()
    })
    for
      n in [
        0, 127, 128, 2047, 2048, 65535, 65536, 2097151, 2097152, 67108863, 67108864,
        2147483647,
      ] {
      let frame = enc.encode(raw, n)
      assert_true(frame.length() < raw.length())
      assert_eq(enc.decode(frame), raw)
    }
    let frame = enc.encode(raw, 0)
    for size in 0..<frame.length() {
      assert_true((Some(enc.decode(frame[:size])) catch { _ => None }) is None)
    }
    for idx in 0..<frame.length() {
      let changed = Bytes::makei(frame.length(), i => {
        if i == idx {
          frame[i] ^ b'\x01'
        } else {
          frame[i]
        }
      })
      assert_true((Some(enc.decode(changed)) catch { _ => None }) is None)
    }
  }
}
