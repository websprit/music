///|
priv type Handle

///|
extern "c" fn create(encoder : Bool, bitrate : Int32) -> Handle = "moonplay_opus_new"

///|
#borrow(handle)
extern "c" fn lookahead(handle : Handle) -> Int32 = "moonplay_opus_lookahead"

///|
#borrow(handle)
extern "c" fn bitrate(handle : Handle, rate : Int32) -> Int32 = "moonplay_opus_bitrate"

///|
/// Adjust the encoder without resetting its history.
pub fn Encoder::set_bitrate(self : Encoder, rate : Int32) -> Bool {
  bitrate(self.handle, rate) == 0
}

///|
/// Reconstruct one missing 20 ms packet using the ongoing decoder state.
pub fn Decoder::conceal(self : Decoder) -> Bytes raise {
  let output = FixedArray::make(3840, b'\x00')
  guard process(self.handle, b"", output) == 3840 else {
    fail("Opus concealment failed")
  }
  Bytes::from_array(output)
}

///|
#borrow(handle, input, output)
extern "c" fn process(
  handle : Handle,
  input : Bytes,
  output : FixedArray[Byte],
) -> Int32 = "moonplay_opus_process"

///|
pub struct Encoder {
  priv handle : Handle
  delay_us : Int64
}

///|
pub struct Decoder {
  priv handle : Handle
}

///|
/// A shared 20 ms 48 kHz stereo encoder. None indicates libopus is unavailable.
pub fn Encoder::new(bitrate~ : Int32 = 192000) -> Encoder? {
  if bitrate < 6000 || bitrate > 510000 {
    return None
  }
  let handle = create(true, bitrate)
  let samples = lookahead(handle)
  if samples < 0 {
    return None
  }
  Some({ handle, delay_us: (samples.to_int64() * 1000000L + 24000L) / 48000L, })
}

///|
pub fn Decoder::new() -> Decoder? {
  let handle = create(false, 0)
  if lookahead(handle) != 0 {
    return None
  }
  Some({ handle, })
}

///|
pub fn Encoder::encode(self : Encoder, pcm16 : Bytes) -> Bytes raise {
  guard pcm16.length() == 3840 else {
    fail("Opus requires 960 stereo S16LE frames")
  }
  let output = FixedArray::make(4000, b'\x00')
  let n = process(self.handle, pcm16, output)
  guard n > 0 && n <= output.length() else { fail("Opus encode failed") }
  Bytes::from_array(output[:n])
}

///|
pub fn Decoder::decode(self : Decoder, packet : BytesView) -> Bytes raise {
  guard packet.length() > 0 && packet.length() <= 4000 else {
    fail("invalid Opus packet length")
  }
  let output = FixedArray::make(3840, b'\x00')
  guard process(self.handle, packet.to_owned(), output) == 3840 else {
    fail("expected a 20 ms stereo Opus packet")
  }
  Bytes::from_array(output)
}
