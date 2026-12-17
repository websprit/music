///|
/// Unauthenticated service information. The calling application decides
/// whether to connect. Discovery itself never handles a credential.
#derive(Eq, ToJson)
pub(all) struct Endpoint {
  name : String
  server_id : String?
  host : String
  port : Int32
  auth : String
  path : String
}

///|
fn read_text(data : BytesView) -> Map[String, String] raise {
  let values : Map[String, String] = Map([])
  let mut pos = 0
  while pos < data.length() {
    let size = data[pos].to_int()
    pos += 1
    guard pos + size <= data.length() else { fail("short TXT value") }
    let text = @utf8.decode(data[pos:pos + size])
    pos += size
    if text.split_once("=") is Some((key, value)) {
      let key = key.to_lower().to_owned()
      if key is ("auth" | "path" | "name" | "server_id") {
        guard !values.contains(key) && !value.iter().any(c => c.is_control()) else {
          fail("invalid TXT field")
        }
        values[key] = value.to_owned()
      }
    }
  }
  values
}

///|
/// Match all four records in the same datagram and require the advertised
/// A record to match the UDP sender. Never follow an advertised redirect.
pub fn parse_reply(
  data : Bytes,
  ip : UInt32,
  port : Int32,
  speaker~ : Bool = false,
) -> Array[Endpoint] raise {
  let domain = if speaker { SPEAKER_SERVICE } else { SERVICE }
  guard port == 5353 && usable(ip) else { return [] }
  let packet = Packet::parse(data)
  guard packet.id == 0 && (packet.flags & 0x8000) != 0 else { return [] }
  let cursor = packet.cursor
  let instances : Map[String, String] = Map([])
  let services : Map[String, (Int32, String)] = Map([])
  let texts : Map[String, Map[String, String]] = Map([])
  let addresses : Map[String, Bool] = Map([])
  for _ in 0..<packet.records {
    let owner = cursor.name().to_lower()
    let kind = cursor.u16()
    let cls = cursor.u16()
    let ttl = cursor.u32()
    let size = cursor.u16()
    let end = cursor.offset + size
    guard end <= data.length() else { fail("truncated DNS record") }
    if (cls & 0x7fff) != 1 || ttl == 0U {
      cursor.offset = end
      continue
    }
    match kind {
      12 if owner == domain => {
        let instance = cursor.name()
        if instance.to_lower().has_suffix("." + domain) &&
          instance.split(".").count() == 4 &&
          instance.before(".") is Some(label) {
          instances[instance.to_lower()] = label.to_owned()
        }
      }
      33 if owner.has_suffix("." + domain) => {
        ignore(cursor.take(4))
        let port = cursor.u16()
        let host = cursor.name().to_lower()
        if port > 0 && host.has_suffix(".local") {
          services[owner] = (port, host)
        }
      }
      16 if owner.has_suffix("." + domain) =>
        texts[owner] = read_text(cursor.take(size))
      1 => {
        guard size == 4 else { fail("invalid DNS A record") }
        if cursor.u32() == ip {
          addresses[owner] = true
        }
      }
      _ => cursor.offset = end
    }
    guard cursor.offset == end else { fail("DNS record length mismatch") }
  }
  guard cursor.offset == data.length() else { fail("trailing DNS data") }
  let results : Array[Endpoint] = []
  for key, label in instances {
    guard services.get(key) is Some((port, host)) &&
      addresses.contains(host) &&
      texts.get(key) is Some(txt) &&
      txt.get("path") == Some(@core.WS_PATH) else {
      continue
    }
    let auth = txt.get_or_default("auth", "unknown")
    guard auth is ("none" | "bearer" | "unknown") else { continue }
    let name = txt.get_or_default("name", label)
    guard !name.trim().is_empty() && !name.iter().any(c => c.is_control()) else {
      continue
    }
    let server_id = txt.get("server_id")
    if server_id is Some(id) &&
      (
        id.trim().is_empty() ||
        id.iter().any(c => c.is_control()) ||
        @utf8.encode(id).length() > 128
      ) {
      continue
    }
    let host = [ip >> 24, (ip >> 16) & 255U, (ip >> 8) & 255U, ip & 255U]
      .map(n => n.to_string())
      .join(".")
    results.push({ name, server_id, host, port, auth, path: @core.WS_PATH, })
  }
  results
}
