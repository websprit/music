///|
pub const RESPONSE : UInt16 = 1

///|
pub const HEARTBEAT : UInt16 = 2

///|
/// Hash the UTF-8 bytes, including non-ASCII speaker identifiers.
pub fn device_hash(client_id : String) -> UInt32 {
  let mut hash = 2166136261U
  for byte in @utf8.encode(client_id) {
    hash = (hash ^ byte.to_uint()) * 16777619U
  }
  hash
}

///|
/// Version 1 is implicit. T4 is measured at the receiver and never transmitted.
#derive(Eq)
pub(all) struct SyncPacket {
  flags : UInt16
  device_hash : UInt32
  seq : UInt32
  t1_us : Int64
  t2_us : Int64
  t3_us : Int64
}

///|
pub fn SyncPacket::encode(self : SyncPacket) -> Bytes {
  let out = @buffer.Buffer(capacity=40)
  out.write_bytesview(b"UGSY")
  out.write_uint16_be(1)
  out.write_uint16_be(self.flags)
  out.write_uint_be(self.device_hash)
  out.write_uint_be(self.seq)
  out.write_int64_be(self.t1_us)
  out.write_int64_be(self.t2_us)
  out.write_int64_be(self.t3_us)
  out.to_bytes()
}

///|
/// Accept trailing bytes like the original C++ and Rust decoders.
pub fn SyncPacket::decode(data : BytesView) -> SyncPacket raise WireError {
  guard data
    is [
      u32be(magic),
      u16be(version),
      u16be(flags),
      u32be(device_hash),
      u32be(seq),
      i64be(t1_us),
      i64be(t2_us),
      i64be(t3_us),
      ..,
    ] else {
    raise ShortPacket(data.length())
  }
  guard magic == 0x55475359U else { raise InvalidMagic }
  guard version == 1 else {
    raise UnsupportedVersion(version.reinterpret_as_int())
  }
  { flags: flags.to_uint16(), device_hash, seq, t1_us, t2_us, t3_us, }
}

///|
pub fn SyncPacket::is_response(self : SyncPacket) -> Bool {
  (self.flags & RESPONSE) != 0
}
