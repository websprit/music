// MoonBit port of the Rust sender's src/audio/flac.rs.
// SPDX-License-Identifier: Apache-2.0

///|
priv struct Writer {
  out : @buffer.Buffer
  mut pending : Int32
  mut bits : Int32
}

///|
/// Append up to 24 bits MSB first. Only the lowest pending byte is retained.
fn Writer::put(self : Writer, value : Int32, count : Int32) -> Unit {
  self.pending = (self.pending << count) | (value & ((1 << count) - 1))
  self.bits += count
  while self.bits >= 8 {
    self.bits -= 8
    self.out.write_byte((self.pending >> self.bits).to_byte())
  }
  self.pending = self.pending & ((1 << self.bits) - 1)
}

///|
fn Writer::rice(self : Writer, value : Int32, k : Int32) -> Unit {
  let mut zeros = value >> k
  while zeros >= 24 {
    self.put(0, 24)
    zeros -= 24
  }
  self.put(1, zeros + 1)
  self.put(value, k)
}

///|
fn Writer::subframe(
  self : Writer,
  samples : Array[Int32],
  bits : Int32,
) -> Unit {
  if samples.iter().all(s => s == samples[0]) {
    self.put(0, 8)
    self.put(samples[0], bits)
    return
  }
  // Compare fixed predictors against verbatim, charging all warm-up,
  // parameter and residual bits. The v1 sender uses one Rice partition.
  let n = samples.length()
  let mut best_cost = 8 + n * bits
  let mut best_order = -1
  let mut best_k = 0
  let residuals = Array::make(n, 0)
  for order in 0..<5 {
    let mut sum = 0L
    for i in order..<n {
      let r = samples[i] - predict(samples, i, order)
      sum += r.abs().to_int64()
      residuals[i] = (r << 1) ^ (r >> 31)
    }
    let mean = (sum / (n - order).to_int64()).to_int()
    let k = (32 - mean.clz()).min(14)
    let mut cost = 18 + order * bits
    for i in order..<n {
      let q = residuals[i] >> k
      if q > 4096 {
        cost = best_cost
        break
      }
      cost += q + 1 + k
      if cost >= best_cost {
        break
      }
    }
    if cost < best_cost {
      best_cost = cost
      best_order = order
      best_k = k
    }
  }
  if best_order < 0 {
    self.put(2, 8)
    for sample in samples {
      self.put(sample, bits)
    }
    return
  }
  self.put(16 + 2 * best_order, 8)
  for i in 0..<best_order {
    self.put(samples[i], bits)
  }
  self.put(best_k, 10)
  for i in best_order..<n {
    let r = samples[i] - predict(samples, i, best_order)
    self.rice((r << 1) ^ (r >> 31), best_k)
  }
}

///|
fn write_number(out : @buffer.Buffer, n : Int32) -> Unit {
  if n < 128 {
    out.write_byte(n.to_byte())
    return
  }
  let count = if n < 0x800 {
    2
  } else if n < 0x10000 {
    3
  } else if n < 0x200000 {
    4
  } else if n < 0x4000000 {
    5
  } else {
    6
  }
  out.write_byte(((0xff << (8 - count)) | (n >> ((count - 1) * 6))).to_byte())
  for i = count - 2; i >= 0; i = i - 1 {
    out.write_byte((0x80 | ((n >> (6 * i)) & 63)).to_byte())
  }
}

///|
/// One wire packet is one FLAC frame. Input is interleaved S16LE or S24LE.
pub fn Stream::encode(
  self : Stream,
  pcm : BytesView,
  number : Int32,
) -> Bytes raise {
  let frames = self.format.pcm_frames(pcm)
  guard number >= 0 && frames >= 16 && frames <= self.block else {
    fail("invalid FLAC block")
  }
  let width = self.format.bit_depth / 8
  let out = @buffer.Buffer(capacity=pcm.length() + 18)
  out.write_bytesview(b"\xff\xf8")
  out.write_byte(
    ((if frames <= 256 { 0x60 } else { 0x70 }) | self.rate_code).to_byte(),
  )
  out.write_byte((0x10 | (self.size_code << 1)).to_byte())
  write_number(out, number)
  if frames <= 256 {
    out.write_byte((frames - 1).to_byte())
  } else {
    out.write_uint16_be((frames - 1).to_uint16())
  }
  out.write_byte(crc8(out.to_bytes()).to_byte())
  let writer : Writer = { out, pending: 0, bits: 0, }
  let channel = Array::make(frames, 0)
  for side in 0..<2 {
    for i in 0..<frames {
      let start = (i * 2 + side) * width
      let low = pcm[start].to_int() | (pcm[start + 1].to_int() << 8)
      channel[i] = if width == 2 {
        low << 16 >> 16
      } else {
        (low | (pcm[start + 2].to_int() << 16)) << 8 >> 8
      }
    }
    writer.subframe(channel, self.format.bit_depth)
  }
  if writer.bits > 0 {
    writer.put(0, 8 - writer.bits)
  }
  out.write_uint16_be(crc16(out.to_bytes()).to_uint16())
  out.to_bytes()
}
