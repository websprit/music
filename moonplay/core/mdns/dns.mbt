///|
/// Small IPv4 DNS-SD profile used by the moonplay server and speaker.
/// See RFC 6762 section 6.7 and RFC 6763 sections 5 and 6.
const SERVICE : String = "_moonplay-server._tcp.local"

///|
const SPEAKER_SERVICE : String = "_moonplay-speaker._tcp.local"

///|
pub const MAX_PACKET : Int32 = 4096

///|
priv struct Cursor {
  data : Bytes
  mut offset : Int32
}

///|
fn Cursor::take(self : Cursor, n : Int32) -> BytesView raise {
  let pos = self.offset
  guard n >= 0 && n <= self.data.length() - pos else { fail("short DNS field") }
  self.offset += n
  self.data[pos:self.offset]
}

///|
fn Cursor::u16(self : Cursor) -> Int32 raise {
  guard self.take(2) is [u16be(n)] else { fail("missing DNS integer") }
  n.reinterpret_as_int()
}

///|
fn Cursor::u32(self : Cursor) -> UInt32 raise {
  guard self.take(4) is [u32be(n)] else { fail("missing DNS integer") }
  n
}

///|
/// A compression pointer terminates the wire name. Follow only backward
/// references and bound both the expanded length and number of jumps.
fn Cursor::name(self : Cursor) -> String raise {
  let parts : Array[String] = []
  let mut return_pos = -1
  let mut limit = self.offset
  let mut size = 1
  let mut jumps = 0
  for ;; {
    let n = self.take(1)[0].to_int()
    if n == 0 {
      break
    }
    if (n & 0xc0) == 0xc0 {
      let ptr = (n & 63) * 256 + self.take(1)[0].to_int()
      guard ptr >= 12 && ptr < limit && jumps < 16 else {
        fail("bad DNS pointer")
      }
      if return_pos < 0 {
        return_pos = self.offset
      }
      limit = ptr
      jumps += 1
      self.offset = ptr
      continue
    }
    size += n + 1
    guard n <= 63 && size <= 255 else { fail("bad DNS label length") }
    let label = @utf8.decode(self.take(n))
    guard !label.contains(".") && !label.iter().any(c => c.is_control()) else {
      fail("invalid moonplay DNS label")
    }
    parts.push(label)
  }
  if return_pos >= 0 {
    self.offset = return_pos
  }
  parts.join(".")
}

///|
fn dns_name(name : String) -> Bytes {
  let out = @buffer.Buffer()
  for label in name.split(".") {
    let data = @utf8.encode(label)
    out.write_byte(data.length().to_byte())
    out.write_bytesview(data)
  }
  out.write_byte(0)
  out.to_bytes()
}

///|
pub fn query(speaker~ : Bool = false) -> Bytes {
  b"\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00" +
  dns_name(if speaker { SPEAKER_SERVICE } else { SERVICE }) +
  b"\x00\x0c\x80\x01"
}

///|
priv struct Question {
  name : String
  kind : Int32
  cls : Int32
}

///|
priv struct Packet {
  id : Int32
  flags : Int32
  questions : Array[Question]
  records : Int32
  cursor : Cursor
}

///|
fn Packet::parse(data : Bytes) -> Packet raise {
  guard data.length() <= MAX_PACKET else { fail("oversized DNS packet") }
  let cursor : Cursor = { data, offset: 0, }
  let id = cursor.u16()
  let flags = cursor.u16()
  let n = cursor.u16()
  let records = cursor.u16() + cursor.u16() + cursor.u16()
  guard (flags & 0x7a0f) == 0 && n <= 16 && records <= 96 else {
    fail("invalid DNS header")
  }
  let questions : Array[Question] = []
  for _ in 0..<n {
    let name = cursor.name()
    let kind = cursor.u16()
    let cls = cursor.u16()
    questions.push({ name, kind, cls, })
  }
  { id, flags, questions, records, cursor, }
}

///|
fn record(
  out : @buffer.Buffer,
  name : Bytes,
  kind : Int32,
  cls : Int32,
  ttl : UInt32,
  value : Bytes,
) -> Unit {
  out.write_bytesview(name)
  out.write_uint16_be(kind.to_uint16())
  out.write_uint16_be(cls.to_uint16())
  out.write_uint_be(ttl)
  out.write_uint16_be(value.length().to_uint16())
  out.write_bytesview(value)
}

///|
fn pointer(offset : Int32) -> Bytes {
  let p = @buffer.Buffer()
  p.write_uint16_be((0xc000 | offset).to_uint16())
  p.to_bytes()
}
