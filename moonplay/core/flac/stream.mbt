// Adapted from the Rust sender's src/audio/flac.rs for the v1 stereo profile.
// SPDX-License-Identifier: Apache-2.0

///|
/// Format here is the corresponding decoded stereo PCM format.
pub struct Stream {
  priv format : @core.AudioFormat
  priv block : Int32
  priv rate_code : Int32
  priv size_code : Int32
}

///|
pub fn Stream::new(pcm : @core.AudioFormat) -> Stream raise {
  guard pcm.is_playable() else { fail("unsupported FLAC format") }
  let rate_code = match pcm.sample_rate {
    8000 => 4
    12000 => 0
    16000 => 5
    22050 => 6
    24000 => 7
    32000 => 8
    176400 => 2
    44100 => 9
    48000 => 10
    88200 => 1
    96000 => 11
    192000 => 3
    _ => fail("invalid FLAC sample rate")
  }
  {
    format: pcm,
    block: pcm.sample_rate / 50,
    rate_code,
    size_code: if pcm.bit_depth == 16 {
      4
    } else {
      6
    },
  }
}

///|
/// FLAC file magic, one final STREAMINFO block, 20 ms fixed block size.
/// Live streams have no declared sample count, frame byte sizes or MD5.
pub fn Stream::header(self : Stream) -> Bytes {
  let out = @buffer.Buffer(capacity=42)
  out.write_bytesview(b"fLaC\x80\x00\x00\x22")
  out.write_uint16_be(self.block.to_uint16())
  out.write_uint16_be(self.block.to_uint16())
  out.write_bytesview(Bytes::make(6, 0))
  out.write_int64_be(
    (self.format.sample_rate.to_int64() << 44) |
    (1L << 41) |
    ((self.format.bit_depth - 1).to_int64() << 36),
  )
  out.write_bytesview(Bytes::make(16, 0))
  out.to_bytes()
}

///|
pub fn Stream::codec_header(self : Stream) -> String {
  @base64.encode(self.header())
}

///|
pub fn Stream::check_header(self : Stream, encoded : String) -> Unit raise {
  guard encoded.length() == 56 && @base64.decode(encoded) == self.header() else {
    fail("expected live FLAC STREAMINFO for negotiated format")
  }
}

///|
fn crc8(data : BytesView) -> Int32 {
  let mut crc = 0
  for b in data {
    crc = crc ^ b.to_int()
    for _ in 0..<8 {
      crc = ((crc << 1) ^ (if (crc & 0x80) != 0 { 7 } else { 0 })) & 0xff
    }
  }
  crc
}

///|
let crc16_table : FixedArray[Int32] = FixedArray::makei(256, i => {
  let mut c = i << 8
  for _ in 0..<8 {
    c = ((c << 1) ^ (if (c & 0x8000) != 0 { 0x8005 } else { 0 })) & 0xffff
  }
  c
})

///|
fn crc16(data : BytesView) -> Int32 {
  let mut crc = 0
  for byte in data {
    crc = ((crc << 8) & 0xffff) ^ crc16_table[(crc >> 8) ^ byte.to_int()]
  }
  crc
}

///|
/// All predictions and residuals fit Int for signed samples up to 24 bits.
fn predict(samples : Array[Int32], i : Int32, order : Int32) -> Int32 {
  match order {
    0 => 0
    1 => samples[i - 1]
    2 => 2 * samples[i - 1] - samples[i - 2]
    3 => 3 * samples[i - 1] - 3 * samples[i - 2] + samples[i - 3]
    _ =>
      4 * samples[i - 1] -
      6 * samples[i - 2] +
      4 * samples[i - 3] -
      samples[i - 4]
  }
}
