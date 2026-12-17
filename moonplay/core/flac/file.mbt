///|
/// STREAMINFO for a seekable native FLAC recording. Files may use different
/// block sizes, subframes and channel assignments than a v1 network packet.
pub struct Recording {
  rate : Int32
  channels : Int32
  bits : Int32
  frames : Int64
  max_bytes : Int32
  priv min_block : Int32
  priv max_block : Int32
}

///|
pub fn Recording::parse(info : BytesView) -> Recording raise {
  guard info is [u16be(minimum), u16be(maximum), ..] &&
    info.length() == 34 &&
    info[10:18] is [i64be(fields)] else {
    fail("expected FLAC STREAMINFO")
  }
  let min_block = minimum.reinterpret_as_int()
  let max_block = maximum.reinterpret_as_int()
  let rate = ((fields >> 44) & 0xfffffL).to_int()
  let bits = ((fields >> 36) & 31L).to_int() + 1
  let channels = ((fields >> 41) & 7L).to_int() + 1
  let frames = fields & 0xfffffffffL
  let max_bytes = (info[7].to_int() << 16) |
    (info[8].to_int() << 8) |
    info[9].to_int()
  guard @core.playback_rates().contains(rate) &&
    channels <= 2 &&
    bits is (16 | 24) &&
    min_block >= 16 &&
    max_block >= min_block &&
    frames > 0L &&
    max_bytes <= 1048576 else {
    fail("unsupported FLAC rate, depth, channels, block size or sample count")
  }
  // Bound a single read even when a recording omits the maximum frame size.
  {
    rate,
    channels,
    bits,
    frames,
    min_block,
    max_block,
    max_bytes: if max_bytes == 0 {
      1048576
    } else {
      max_bytes
    },
  }
}

///|
/// Interleaved stereo, signed 24-bit, with a file-relative sample position.
pub struct Block {
  first : Int64
  bytes : Int32
  samples : Array[Int32]
}

///|
fn Recording::header(
  self : Recording,
  r : Reader,
) -> (Int64, Int32, Int32) raise {
  guard r.take(15) == 0x7ffc else { fail("invalid FLAC sync") }
  let variable = r.take(1) != 0
  let code = r.take(4)
  let rate_code = r.take(4)
  let mode = r.take(4)
  let depth = r.take(3)
  guard r.take(1) == 0 &&
    (
      mode == self.channels - 1 ||
      (self.channels == 2 && mode >= 8 && mode <= 10)
    ) &&
    (
      depth == 0 ||
      (depth == 4 && self.bits == 16) ||
      (depth == 6 && self.bits == 24)
    ) else {
    fail("inconsistent FLAC channel assignment or depth")
  }
  let number = r.number(variable)
  let count = read_block(code, r)
  let first = if variable { number } else { number * self.max_block.to_int64() }
  let last = first + count.to_int64()
  guard count <= self.max_block &&
    last <= self.frames &&
    (last == self.frames || count >= self.min_block) &&
    (variable || count == self.max_block || last == self.frames) else {
    fail("invalid FLAC sample range")
  }
  let rate = match rate_code {
    0 => self.rate
    1 => 88200
    2 => 176400
    3 => 192000
    4 => 8000
    5 => 16000
    6 => 22050
    7 => 24000
    8 => 32000
    9 => 44100
    10 => 48000
    11 => 96000
    12 => r.take(8) * 1000
    13 => r.take(16)
    14 => r.take(16) * 10
    _ => fail("invalid FLAC rate code")
  }
  let header_check = crc8(r.data[:r.offset])
  guard rate == self.rate && r.take(8) == header_check else {
    fail("invalid FLAC frame rate or header CRC8")
  }
  (first, count, mode)
}

///|
/// Decode just the first frame of a bounded read. Validate CRC and sample
/// ranges before returning any PCM to the scheduler.
pub fn Recording::decode(self : Recording, data : BytesView) -> Block raise {
  let r : Reader = {
    data: data[:data.length().min(self.max_bytes)],
    offset: 0,
    pending: 0,
    bits: 0,
  }
  let (first, count, mode) = self.header(r)
  let a = r.subframe(
    count,
    if mode == 9 {
      self.bits + 1
    } else {
      self.bits
    },
    live=false,
  )
  let b = if self.channels == 1 {
    a
  } else {
    r.subframe(
      count,
      if mode == 8 || mode == 10 {
        self.bits + 1
      } else {
        self.bits
      },
      live=false,
    )
  }
  guard r.take(r.bits) == 0 else { fail("invalid FLAC frame padding") }
  let crc = crc16(data[:r.offset])
  guard crc == r.take(16) else { fail("invalid FLAC frame CRC16") }
  let samples = Array::make(count * 2, 0)
  let limit = 1 << (self.bits - 1)
  for i in 0..<count {
    let (l, right) = match mode {
      8 => (a[i], a[i] - b[i])
      9 => (a[i] + b[i], b[i])
      10 => {
        // Preserve the low bit of an odd (including negative) side sample.
        let right = a[i] - (b[i] >> 1)
        (right + b[i], right)
      }
      _ => (a[i], b[i])
    }
    guard l >= -limit && l < limit && right >= -limit && right < limit else {
      fail("invalid FLAC reconstructed stereo")
    }
    samples[i * 2] = l << (24 - self.bits)
    samples[i * 2 + 1] = right << (24 - self.bits)
  }
  { first, samples, bytes: r.offset, }
}

///|
/// Seek helper. Require a valid header and frame CRC at a candidate sync
/// byte before using its sample index to narrow a binary search.
pub fn Recording::find_block(
  self : Recording,
  window : BytesView,
) -> (Int32, Block)? {
  let mut from = 0
  while from + 8 < window.length() {
    guard window[from:].find(b"\xff") is Some(off) else { break }
    let pos = from + off
    from = pos + 1
    if from >= window.length() || (window[from] & b'\xfe') != b'\xf8' {
      continue
    }
    let block = self.decode(window[pos:]) catch { _ => continue }
    return Some((pos, block))
  }
  None
}
