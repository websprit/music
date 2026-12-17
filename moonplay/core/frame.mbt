///|
/// moonplay v1 binary frames carry a signed big-endian presentation time.
/// The payload view keeps the original packet alive without a second PCM copy.
pub(all) struct Frame {
  kind : Byte
  timestamp_us : Int64
  payload : BytesView
}

///|
pub const AUDIO_CHUNK : Byte = 4

///|
pub(all) suberror WireError {
  ShortFrame(Int32)
  ShortPacket(Int32)
  InvalidMagic
  UnsupportedVersion(Int32)
  InvalidMessage(String)
  InvalidPcm
}

///|
/// Unknown message types are preserved for role-specific dispatch.
pub fn Frame::decode(data : BytesView) -> Frame raise WireError {
  guard data is [kind, i64be(timestamp_us), .. payload] else {
    raise ShortFrame(data.length())
  }
  { kind, timestamp_us, payload, }
}

///|
pub fn Frame::encode(self : Frame) -> Bytes {
  let out = @buffer.Buffer(capacity=9 + self.payload.length())
  out.write_byte(self.kind)
  out.write_int64_be(self.timestamp_us)
  out.write_bytesview(self.payload)
  out.to_bytes()
}

///|
/// The first player profile uses interleaved, signed little-endian PCM.
#derive(Eq, ToJson, FromJson)
pub(all) struct AudioFormat {
  codec : String
  sample_rate : Int32
  channels : Int32
  bit_depth : Int32
}

///|
pub fn AudioFormat::is_pcm(self : AudioFormat) -> Bool {
  self.codec == "pcm" &&
  self.sample_rate > 0 &&
  self.sample_rate <= 384000 &&
  self.channels is (1 | 2) &&
  self.bit_depth is (16 | 24 | 32)
}

///|
pub fn playback_rates() -> Array[Int32] {
  [
    48000, 44100, 96000, 88200, 192000, 32000, 24000, 22050, 16000, 12000, 8000,
    176400,
  ]
}

///|
pub fn AudioFormat::is_playable(self : AudioFormat) -> Bool {
  self.codec == "pcm" &&
  self.channels == 2 &&
  self.bit_depth is (16 | 24) &&
  playback_rates().contains(self.sample_rate)
}

///|
pub fn opus_format() -> AudioFormat {
  { codec: "opus", sample_rate: 48000, channels: 2, bit_depth: 16, }
}

///|
pub fn AudioFormat::pcm_frames(
  self : AudioFormat,
  payload : BytesView,
) -> Int32 raise WireError {
  guard self.is_pcm() else { raise InvalidPcm }
  let stride = self.channels * (self.bit_depth / 8)
  guard payload.length() > 0 && payload.length() % stride == 0 else {
    raise InvalidPcm
  }
  payload.length() / stride
}
