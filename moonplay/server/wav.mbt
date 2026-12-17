///|
/// Integer and IEEE Float32 PCM WAV source using bounded positional reads. Unknown RIFF chunks
/// are skipped with their optional padding byte. Only whole frames are read.
priv struct Wav {
  file : @fs.File
  rate : Int32
  channels : Int32
  width : Int32
  floating : Bool
  start : Int64
  frames : Int64
}

///|
async fn Wav::read_header(file : @fs.File) -> Wav {
  let file_size = file.size()
  let riff = file.read_exactly_at(12, position=0L)
  guard riff[:4] == b"RIFF" && riff[8:] == b"WAVE" else {
    fail("invalid RIFF/WAVE header")
  }
  guard riff[4:8] is [u32le(payload_size)] else { fail("missing RIFF size") }
  let size = payload_size.to_int64() + 8L
  guard size >= 12L && size <= file_size else {
    fail("truncated RIFF container")
  }
  let mut pos = 12L
  let mut rate = 0
  let mut channels = 0
  let mut width = 0
  let mut floating = false
  while pos + 8L <= size {
    let header = file.read_exactly_at(8, position=pos)
    guard header[4:] is [u32le(length)] else { fail("invalid RIFF chunk") }
    let len = length.to_int64()
    pos += 8L
    guard len <= size - pos else { fail("truncated RIFF chunk") }
    if header[:4] == b"fmt " {
      guard len >= 16L && len <= 65536L else { fail("invalid WAV fmt length") }
      let fmt = file.read_exactly_at(len.min(40L).to_int(), position=pos)
      guard fmt
        is [
          u16le(tag),
          u16le(count),
          u32le(hz),
          u32le(_),
          u16le(align),
          u16le(bits),
          ..,
        ] else {
        fail("truncated WAV format")
      }
      let subtype = if tag == 0xfffe &&
        len >= 40L &&
        fmt[26:40] ==
        b"\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x71" &&
        fmt[24:26] is [u16le(value)] {
        value
      } else {
        tag
      }
      floating = subtype == 3
      guard (subtype == 1 || (floating && bits == 32)) &&
        count >= 1 &&
        count <= 8 &&
        bits is (16 | 24 | 32) &&
        align == count * (bits / 8) &&
        input_rate(hz.reinterpret_as_int()) else {
        fail("expected 1-8 channel PCM WAV with a supported sample rate")
      }
      rate = hz.reinterpret_as_int()
      channels = count.reinterpret_as_int()
      width = bits.reinterpret_as_int() / 8
    } else if header[:4] == b"data" {
      guard width > 0 else { fail("WAV data precedes format") }
      let stride = (channels * width).to_int64()
      guard len > 0L && len % stride == 0L else {
        fail("empty or incomplete WAV data")
      }
      let frames = len / stride
      return { file, rate, channels, width, floating, start: pos, frames, }
    }
    pos += len + len % 2L
  }
  fail("missing WAV data chunk")
}

///|
async fn Wav::chunk(
  self : Wav,
  first_frame : Int64,
  count? : Int32,
) -> Array[Int32] {
  let stride = self.channels * self.width
  pcm_chunk(
    count.unwrap_or(self.rate / 50),
    self.channels,
    self.width,
    self.frames,
    first_frame,
    (offset, count) => {
      self.file.read_exactly_at(
        count * stride,
        position=self.start + offset * stride.to_int64(),
      )
    },
    floating=self.floating,
  )
}

///|
/// Loop seamlessly even when the clip is shorter than one tick. A reader
/// runs at most twice per tick, regardless of how many loops it contains.
async fn pcm_chunk(
  count : Int32,
  channels : Int32,
  width : Int32,
  frames : Int64,
  first_frame : Int64,
  read_at : async (Int64, Int32) -> Bytes,
  floating~ : Bool = false,
) -> Array[Int32] {
  let stride = channels * width
  let begin = first_frame % frames
  let unique = frames.min(count.to_int64()).to_int()
  let first = (frames - begin).min(unique.to_int64()).to_int()
  let head = read_at(begin, first)
  guard head.length() == first * stride else { fail("invalid PCM read size") }
  let raw = if first == unique {
    head
  } else {
    let tail = read_at(0L, unique - first)
    guard tail.length() == (unique - first) * stride else {
      fail("invalid PCM read size")
    }
    head + tail
  }
  let samples = Array::makei(count * channels, i => {
    let base = i % (unique * channels) * width
    let end = base + width
    pcm_sample(raw, end, width, floating)
  })
  stereo(samples, channels)
}

///|
/// Signed little-endian or IEEE Float32. Convert once into the common
/// signed 24-bit sample domain, including non-finite host samples.
fn pcm_sample(
  raw : Bytes,
  end : Int32,
  width : Int32,
  floating : Bool,
) -> Int32 {
  let low = if width == 2 { 0 } else { raw[end - 3].to_int() }
  let value = low | (raw[end - 2].to_int() << 8) | (raw[end - 1].to_int() << 16)
  if !floating {
    return value << 8 >> 8
  }
  let word = (value << 8) | raw[end - 4].to_int()
  let f = Float::reinterpret_from_uint(word.reinterpret_as_uint()).to_double()
  if f.is_nan() {
    0
  } else {
    round_sample(f.clamp(min=-1.0, max=1.0) * 8388608.0)
  }
}
