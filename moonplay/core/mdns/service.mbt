///|
pub fn usable(ip : UInt32) -> Bool {
  let prefix = ip >> 24
  prefix > 0U && prefix < 224U
}

///|
pub struct Service {
  kind : String
  server_id : String
  instance : String
  host : String
  port : Int32
  ip : UInt32
  bearer : Bool
}

///|
/// Names are a single UTF-8 label, measured in octets.
pub fn Service::new(
  name : String,
  ip : UInt32,
  port : Int32,
  bearer : Bool,
  speaker~ : Bool = false,
  server_id~ : String = "moonplay-local",
) -> Service raise {
  guard usable(ip) && port > 0 && port <= 65535 else {
    fail("moonplay discovery needs a specific IPv4 listen address and port")
  }
  let name = name.trim().to_owned()
  guard !server_id.trim().is_empty() &&
    @utf8.encode(server_id).length() <= 128 &&
    !server_id.iter().any(c => c.is_control()) else {
    fail("invalid server id")
  }
  guard !name.is_empty() &&
    @utf8.encode(name).length() <= 63 &&
    !name.contains(".") &&
    !name.iter().any(c => c.is_control()) else {
    fail("invalid moonplay discovery name")
  }
  let host = "moonplay-\{ip.to_string(radix=16)}-\{port}.local"
  let kind = if speaker { SPEAKER_SERVICE } else { SERVICE }
  { kind, server_id, instance: name + "." + kind, host, port, ip, bearer, }
}

///|
fn Service::response(
  self : Service,
  legacy? : Packet,
  goodbye~ : Bool = false,
) -> Bytes {
  let out = @buffer.Buffer(capacity=512)
  let ttl = if goodbye { 0U } else if legacy is Some(_) { 10U } else { 120U }
  let unique = if legacy is Some(_) { 1 } else { 0x8001 }
  let id = if legacy is Some(q) { q.id } else { 0 }
  let count = if legacy is Some(q) { q.questions.length() } else { 0 }
  out.write_uint16_be(id.to_uint16())
  out.write_uint16_be(0x8400)
  out.write_uint16_be(count.to_uint16())
  out.write_uint16_be(4)
  out.write_uint_be(0)
  if legacy is Some(packet) {
    out.write_bytesview(packet.cursor.data[12:packet.cursor.offset])
  }
  // Compress repeated owner names, keeping SRV targets uncompressed.
  let service = dns_name(self.kind)
  let owner = pointer(out.length() + service.length() + 10)
  record(out, service, 12, 1, ttl, dns_name(self.instance))
  let srv = @buffer.Buffer()
  srv.write_uint_be(0)
  srv.write_uint16_be(self.port.to_uint16())
  srv.write_bytesview(dns_name(self.host))
  let host = pointer(out.length() + owner.length() + 10 + 6)
  record(out, owner, 33, unique, ttl, srv.to_bytes())
  let txt = @buffer.Buffer()
  for
    item in [
      "path=" + @core.WS_PATH,
      // The PTR instance already contains the display name. Leave space
      // for a full 128-byte id in a 512-byte legacy response.
      "api=/api/v1",
      "api_version=1",
      "server_id=" + self.server_id,
      if self.bearer {
        "auth=bearer"
      } else {
        "auth=none"
      },
    ] {
    let value = @utf8.encode(item)
    txt.write_byte(value.length().to_byte())
    txt.write_bytesview(value)
  }
  record(out, owner, 16, unique, ttl, txt.to_bytes())
  let address = @buffer.Buffer()
  address.write_uint_be(self.ip)
  record(out, host, 1, unique, ttl, address.to_bytes())
  out.to_bytes()
}

///|
/// The speaker uses one-shot PTR queries from an ephemeral port. Queries
/// from port 5353 can request unicast (QU) or multicast (QM). Ignore
/// queries with a known-answer list instead of refreshing cached records.
pub fn Service::reply(
  self : Service,
  data : Bytes,
  source_port : Int32,
) -> (Bytes, Bool)? raise {
  let packet = Packet::parse(data)
  guard packet.flags == 0 &&
    packet.records == 0 &&
    packet.cursor.offset == data.length() &&
    source_port > 0 else {
    return None
  }
  let mut matched = false
  let mut multicast = false
  for q in packet.questions {
    let name = q.name.to_lower()
    if (q.cls & 0x7fff) == 1 &&
      (
        (name == self.kind && q.kind is (12 | 255)) ||
        (name == self.instance.to_lower() && q.kind is (16 | 33 | 255)) ||
        (name == self.host && q.kind is (1 | 255))
      ) {
      matched = true
      if (q.cls & 0x8000) == 0 {
        multicast = true
      }
    }
  }
  guard matched else { return None }
  if source_port != 5353 {
    let response = self.response(legacy=packet)
    if response.length() > 512 {
      None
    } else {
      Some((response, true))
    }
  } else {
    Some((self.response(), !multicast))
  }
}

///|
pub fn Service::goodbye(self : Service) -> Bytes {
  self.response(goodbye=true)
}
