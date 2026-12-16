///|
/// The bit reader is shared by local music files and live v1 frames.
priv struct Reader {
  data : BytesView
  mut offset : Int32
  mut pending : Int32
  mut bits : Int32
}

///|
fn Reader::take(self : Reader, count : Int32) -> Int32 raise {
  // An unaligned read wider than 25 bits can overrun a 32-bit accumulator.
  if count > 25 {
    return (self.take(count - 16) << 16) | self.take(16)
  }
  while self.bits < count {
    guard self.offset < self.data.length() else {
      fail("truncated FLAC bitstream")
    }
    self.pending = (self.pending << 8) | self.data[self.offset].to_int()
    self.bits += 8
    self.offset += 1
  }
  self.bits -= count
  (self.pending >> self.bits) & ((1 << count) - 1)
}

///|
fn Reader::signed(self : Reader, width : Int32) -> Int32 raise {
  if width == 0 {
    return 0
  }
  let shift = 32 - width
  self.take(width) << shift >> shift
}

///|
fn Reader::rice(self : Reader, k : Int32, live : Bool) -> Int32 raise {
  let mut zeros = 0
  while self.take(1) == 0 {
    zeros += 1
    if (live && zeros > 4096) || zeros.reinterpret_as_uint() > 0xffffffffU >> k {
      fail("invalid FLAC Rice quotient")
    }
  }
  let u = (zeros << k) | self.take(k)
  guard u != -1 else { fail("invalid FLAC residual") }
  ((u >> 1) & 0x7fffffff) ^ -(u & 1)
}

///|
/// Fixed and LPC residuals use the same partition rules. A live packet only
/// permits a single 4-bit Rice partition and a fixed predictor of order 0..4.
fn Reader::subframe(
  self : Reader,
  frames : Int32,
  depth : Int32,
  live~ : Bool,
) -> Array[Int32] raise {
  let tag = self.take(8)
  guard tag < 128 else { fail("invalid FLAC subframe padding") }
  let mut wasted = tag & 1
  if wasted != 0 {
    guard !live else { fail("unexpected wasted bits") }
    while self.take(1) == 0 {
      wasted += 1
      guard wasted < depth else { fail("invalid wasted bits") }
    }
  }
  let width = depth - wasted
  let kind = tag >> 1
  guard width > 0 else { fail("invalid subframe sample width") }
  if kind == 0 {
    return Array::make(frames, self.signed(width) << wasted)
  }
  let samples = Array::make(frames, 0)
  if kind == 1 {
    for i in 0..<frames {
      samples[i] = self.signed(width) << wasted
    }
    return samples
  }
  let lpc = kind >= 32 && !live
  guard lpc || (kind >= 8 && kind <= 12) else {
    fail("unsupported FLAC subframe")
  }
  let order = if lpc { kind - 31 } else { kind - 8 }
  guard order < frames else { fail("FLAC predictor longer than block") }
  for i in 0..<order {
    samples[i] = self.signed(width)
  }
  let coeff : Array[Int64] = []
  let mut shift = 0
  if lpc {
    let precision = self.take(4) + 1
    shift = self.signed(5)
    guard precision <= 15 && shift >= 0 else { fail("invalid FLAC predictor") }
    for _ in 0..<order {
      coeff.push(self.signed(precision).to_int64())
    }
  }
  let coding = self.take(2)
  let partitions = 1 << self.take(4)
  let partition_len = frames / partitions
  guard coding <= 1 &&
    frames % partitions == 0 &&
    partition_len > order &&
    (!live || (coding == 0 && partitions == 1)) else {
    fail("invalid FLAC residual partition")
  }
  let range = 1L << (width - 1)
  for part in 0..<partitions {
    let k = self.take(4 + coding)
    let escaped = k == (1 << (4 + coding)) - 1
    guard !live || !escaped else { fail("unexpected Rice escape code") }
    let raw = if escaped { self.take(5) } else { 0 }
    let start = if part == 0 { order } else { part * partition_len }
    for i in start..<((part + 1) * partition_len) {
      let residual = if escaped { self.signed(raw) } else { self.rice(k, live) }
      let predicted = if lpc {
        let mut acc = 0L
        for j in 0..<order {
          acc += coeff[j] * samples[i - 1 - j].to_int64()
        }
        acc >> shift
      } else {
        predict(samples, i, order).to_int64()
      }
      let value = predicted + residual.to_int64()
      guard value >= -range && value < range else {
        fail("out-of-range FLAC sample")
      }
      samples[i] = value.to_int()
    }
  }
  if wasted != 0 {
    for i in 0..<frames {
      samples[i] = samples[i] << wasted
    }
  }
  samples
}

///|
/// Variable-block files encode a 36-bit sample number. A fixed-block live
/// stream uses at most 31 bits and can jump on a late join or seek.
fn Reader::number(self : Reader, variable : Bool) -> Int64 raise {
  let first = self.take(8)
  if first < 128 {
    return first.to_int64()
  }
  let count = (0xff - first).clz() - 24
  guard count >= 2 && count <= (if variable { 7 } else { 6 }) else {
    fail("invalid FLAC frame number")
  }
  let mut value = (first & ((1 << (7 - count)) - 1)).to_int64()
  for _ in 1..<count {
    let next = self.take(8)
    guard (next & 0xc0) == 0x80 else { fail("invalid FLAC continuation") }
    value = (value << 6) | (next & 63).to_int64()
  }
  let minimum = if count == 2 { 128L } else { 1L << (5 * count - 4) }
  guard value >= minimum else { fail("non-canonical FLAC frame number") }
  value
}

///|
fn read_block(code : Int32, reader : Reader) -> Int32 raise {
  match code {
    0 => fail("reserved FLAC block size")
    1 => 192
    2 | 3 | 4 | 5 => 576 << (code - 2)
    6 => reader.take(8) + 1
    7 => reader.take(16) + 1
    _ => 256 << (code - 8)
  }
}

///|
/// Verify the frame and header CRCs before exposing any decoded PCM.
pub fn Stream::decode(self : Stream, packet : BytesView) -> Bytes raise {
  let len = packet.length()
  guard len >= 10 &&
    len <= self.block * 2 * (self.format.bit_depth / 8) + 18 &&
    packet[len - 2:] is [u16be(check)] &&
    crc16(packet[:len - 2]) == check.reinterpret_as_int() else {
    fail("invalid FLAC size or CRC16")
  }
  let input : Reader = {
    data: packet[:len - 2],
    offset: 0,
    pending: 0,
    bits: 0,
  }
  guard input.take(16) == 0xfff8 else {
    fail("expected fixed block FLAC frame")
  }
  let block_code = input.take(4)
  guard input.take(4) == self.rate_code &&
    input.take(8) == (0x10 | (self.size_code << 1)) else {
    fail("FLAC frame does not match STREAMINFO")
  }
  ignore(input.number(false))
  let frames = read_block(block_code, input)
  guard frames >= 16 && frames <= self.block else {
    fail("invalid FLAC block size")
  }
  let header_crc = crc8(packet[:input.offset])
  guard input.take(8) == header_crc else { fail("invalid FLAC header CRC8") }
  let bits = self.format.bit_depth
  let left = input.subframe(frames, bits, live=true)
  let right = input.subframe(frames, bits, live=true)
  guard input.offset == len - 2 && input.take(input.bits) == 0 else {
    fail("invalid FLAC padding")
  }
  let pcm = @buffer.Buffer(capacity=frames * 2 * (bits / 8))
  for i in 0..<frames {
    let l = left[i]
    let r = right[i]
    pcm.write_byte(l.to_byte())
    pcm.write_byte((l >> 8).to_byte())
    if bits == 24 {
      pcm.write_byte((l >> 16).to_byte())
    }
    pcm.write_byte(r.to_byte())
    pcm.write_byte((r >> 8).to_byte())
    if bits == 24 {
      pcm.write_byte((r >> 16).to_byte())
    }
  }
  pcm.to_bytes()
}
