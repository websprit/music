///|
/// Native seekable FLAC. Only the current decoded block is retained. Skip
/// metadata by length, including cover art, without copying it to memory.
priv struct FlacFile {
  file : @fs.File
  info : @flac.Recording
  origin : Int64
  end : Int64
  mut offset : Int64
  mut block : @flac.Block
}

///|
async fn FlacFile::open(file : @fs.File) -> FlacFile {
  let end = file.size()
  let data = file.read_exactly_at(42, position=0L)
  guard data[:4] == b"fLaC" &&
    (data[4] & b'\x7f') == b'\x00' &&
    data[5:8] == b"\x00\x00\x22" else {
    fail("missing FLAC STREAMINFO")
  }
  let info = @flac.Recording::parse(data[8:])
  let mut last = data[4] >= b'\x80'
  let mut origin = 42L
  let mut count = 0
  while !last {
    let raw = file.read_exactly_at(4, position=origin)
    let tag = raw[0].to_int()
    let n = (raw[1].to_int() << 16) | (raw[2].to_int() << 8) | raw[3].to_int()
    count += 1
    guard (tag & 127) != 0 && (tag & 127) != 127 && count <= 4096 else {
      fail("invalid FLAC metadata")
    }
    origin += n.to_int64() + 4L
    guard origin < end else { fail("truncated FLAC metadata") }
    last = tag >= 128
  }
  guard origin < end else { fail("empty FLAC file") }
  let first = file.read_exactly_at(
    (end - origin).min(info.max_bytes.to_int64()).to_int(),
    position=origin,
  )
  let block = info.decode(first)
  guard block.first == 0L else { fail("missing first FLAC block") }
  { file, info, origin, end, offset: origin, block, }
}

///|
fn block_end(b : @flac.Block) -> Int64 {
  b.first + (b.samples.length() / 2).to_int64()
}

///|
async fn FlacFile::read_window(
  self : FlacFile,
  pos : Int64,
  length : Int64,
) -> Bytes {
  guard pos >= self.origin && pos < self.end else {
    fail("incomplete FLAC stream")
  }
  self.file.read_exactly_at((self.end - pos).min(length).to_int(), position=pos)
}

///|
/// Seek in byte space without decoding the whole recording, even when no
/// SEEKTABLE is present. A probe spans two maximum frames so it contains
/// at least one full frame unless the probe is already in the last frame.
async fn FlacFile::locate(self : FlacFile, target : Int64) -> Unit {
  if target >= self.block.first && target < block_end(self.block) {
    return
  }
  let width = self.info.max_bytes.to_int64()
  if target == block_end(self.block) || target == 0L {
    let offset = if target == 0L {
      self.origin
    } else {
      self.offset + self.block.bytes.to_int64()
    }
    let next = self.info.decode(self.read_window(offset, width))
    guard next.first == target else { fail("non-contiguous FLAC samples") }
    self.offset = offset
    self.block = next
    return
  }
  let mut lo = self.origin
  let mut hi = self.end
  while hi - lo > width {
    let mid = lo + (hi - lo) / 2L
    let probe = self.read_window(mid, width * 2L)
    if self.info.find_block(probe) is Some((skip, block)) &&
      block.first <= target {
      lo = mid + skip.to_int64()
      if target < block_end(block) {
        self.offset = lo
        self.block = block
        return
      }
      lo += block.bytes.to_int64()
    } else {
      hi = mid
    }
  }
  let window = self.read_window(lo, width * 2L)
  let mut pos = 0
  while pos < window.length() {
    let found = self.info.decode(window[pos:])
    if found.first <= target && target < block_end(found) {
      self.offset = lo + pos.to_int64()
      self.block = found
      return
    }
    if found.first > target {
      break
    }
    pos += found.bytes
  }
  fail("FLAC seek did not find requested sample")
}

///|
async fn FlacFile::chunk(self : FlacFile, first : Int64) -> Array[Int32] {
  let count = self.info.rate / 50
  let unique = self.info.frames.min(count.to_int64()).to_int()
  let samples = Array::make(count * 2, 0)
  let mut filled = 0
  while filled < unique {
    let target = (first + filled.to_int64()) % self.info.frames
    self.locate(target)
    let offset = (target - self.block.first).to_int()
    let frames = (self.block.samples.length() / 2 - offset).min(unique - filled)
    for i in 0..<(frames * 2) {
      samples[filled * 2 + i] = self.block.samples[offset * 2 + i]
    }
    filled += frames
  }
  for i in (unique * 2)..<(count * 2) {
    samples[i] = samples[i - unique * 2]
  }
  samples
}
