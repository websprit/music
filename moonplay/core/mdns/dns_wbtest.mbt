///|
fn fake_service() -> Service raise {
  service_for("书房 moonplay", @socket.Addr::parse("192.0.2.42:8927"), true)
}

///|
test "PTR question uses the moonplay service name, network order and QU bit" {
  let expected = b"\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x10_moonplay-server\x04_tcp\x05local\x00\x00\x0c\x80\x01"
  assert_eq(query(), expected)
  let packet = Packet::parse(query())
  assert_eq(packet.questions.length(), 1)
  assert_eq(packet.questions[0].name, "_moonplay-server._tcp.local")
  assert_eq(packet.questions[0].kind, 12)
  assert_eq(packet.questions[0].cls, 0x8001)
}

///|
test "legacy responses echo the question and ID, omit cache flush and restrict TTL" {
  let svc = fake_service()
  let q = b"\x12\x34" + query()[2:].to_owned()
  guard svc.reply(q, 41321) is Some((answer, true)) else {
    fail("missing unicast response")
  }
  let p = Packet::parse(answer)
  assert_eq(p.id, 0x1234)
  assert_eq(p.flags, 0x8400)
  assert_eq(p.questions.length(), 1)
  assert_eq(p.records, 4)
  assert_eq(answer[12:p.cursor.offset], q[12:])
  for kind in [12, 33, 16, 1] {
    ignore(p.cursor.name())
    assert_eq(p.cursor.u16(), kind)
    assert_eq(p.cursor.u16(), 1)
    assert_eq(p.cursor.u32(), 10U)
    let len = p.cursor.u16()
    ignore(p.cursor.take(len))
  }
  assert_eq(p.cursor.offset, answer.length())
}

///|
test "one response resolves the service, port, name and authentication without credentials" {
  let svc = fake_service()
  let sender = @socket.Addr::parse("192.0.2.42:5353")
  for port in [5353, 50001] {
    guard svc.reply(query(), port) is Some((data, true)) else {
      fail("no answer")
    }
    let reply = answers(data, sender)
    assert_eq(reply.length(), 1)
    let server = reply[0]
    assert_eq(server.name, "书房 moonplay")
    assert_eq(server.server_id, Some("moonplay-local"))
    assert_eq(server.host, "192.0.2.42")
    assert_eq(server.port, 8927)
    assert_eq(server.auth, "bearer")
    assert_eq(server.path, "/moonplay")
    assert_true(
      answers(data, @socket.Addr::parse("192.0.2.43:5353")).is_empty(),
    )
    assert_true(
      answers(data, @socket.Addr::parse("192.0.2.42:9999")).is_empty(),
    )
  }
  assert_true(answers(svc.response(goodbye=true), sender).is_empty())
  let plain = service_for("test", @socket.Addr::parse("192.0.2.42:9000"), false)
  assert_eq(answers(plain.response(), sender)[0].auth, "none")
}

///|
test "query matching accepts only supported types, names and classes" {
  let svc = fake_service()
  let header = query()[:12].to_owned()
  for
    (name, kind) in [
      (SERVICE.to_upper(), 12),
      (svc.instance, 33),
      (svc.instance, 16),
      (svc.host, 1),
      (svc.host, 255),
    ] {
    let q = header +
      dns_name(name) +
      Bytes::from_array([0, kind.to_byte(), 0, 1])
    assert_true(svc.reply(q, 5353) is Some((_, false)))
    assert_true(svc.reply(q, 53001) is Some((_, true)))
  }
  assert_true(
    svc.reply(
      header + dns_name("_other._tcp.local") + b"\x00\x0c\x80\x01",
      5353,
    )
    is None,
  )
  assert_true(
    svc.reply(header + dns_name(SERVICE) + b"\x00\x01\x80\x01", 5353) is None,
  )
  assert_true(
    svc.reply(header + dns_name(SERVICE) + b"\x00\x0c\x80\x03", 5353) is None,
  )
  assert_true(svc.reply(svc.response(), 5353) is None)
}

///|
test "truncation, pointer loops, malformed names and TXT fields fail closed" {
  let svc = fake_service()
  let sender = @socket.Addr::parse("192.0.2.42:5353")
  let data = svc.response()
  for n in 0..<data.length() {
    let result = answers(data[:n].to_owned(), sender) catch { _ => [] }
    assert_true(result.is_empty())
  }
  for n in 0..<query().length() {
    let result = svc.reply(query()[:n].to_owned(), 5353) catch { _ => None }
    assert_true(result is None)
  }
  for
    bad in [
      b"\xc0\x0c", b"\xc0\xff", b"\xc0\x00", b"\x40", b"\x80", b"\x01.\x00", b"\x01\xff\x00",
    ] {
    let header = query()[:12].to_owned()
    assert_true(
      (Some(Packet::parse(header + bad + b"\x00\x0c\x80\x01")) catch {
        _ => None
      })
      is None,
    )
  }
  for txt in [b"\x08name=x", b"\x06name=x\x06NAME=y", b"\x06name=\n"] {
    assert_true((Some(read_text(txt)) catch { _ => None }) is None)
  }
  assert_true(
    (Some(Packet::parse(Bytes::make(MAX_PACKET + 1, 0))) catch { _ => None })
    is None,
  )
}

///|
test "service names use UTF-8 octets and announcements require a concrete IPv4 address" {
  let addr = @socket.Addr::parse("192.0.2.1:65535")
  let longest = "一二三四五六七八九十百千万亿甲乙丙丁戊己庚"
  let service = service_for(longest, addr, false)
  assert_true(
    service.reply(query(), 55555) is Some((b, true)) && b.length() <= 512,
  )
  for name in [longest + "a", "", "  ", "bad.name", "a\nb"] {
    assert_true(
      (Some(service_for(name, addr, false)) catch { _ => None }) is None,
    )
  }
  for host in ["0.0.0.0:65535", "192.0.2.1:0", "224.0.0.251:5353", "[::1]:123"] {
    let addr = @socket.Addr::parse(host)
    assert_true(
      (Some(service_for("bad", addr, false)) catch { _ => None }) is None,
    )
  }
}

///|
test "public app id survives a change of address and maximally sized unicast replies" {
  let id = String::make(128, 'x')
  let name = String::make(63, 'Y')
  for host in ["192.0.2.1", "192.0.2.201"] {
    let service = service_for(
      name,
      @socket.Addr::parse("\{host}:65535"),
      true,
      server_id=id,
    )
    guard service.reply(query(), 54321) is Some((data, true)) else {
      fail("no reply")
    }
    assert_true(data.length() <= 512)
    let sender = @socket.Addr::parse("\{host}:5353")
    let results = answers(data, sender)
    assert_eq(results.length(), 1)
    assert_eq(results[0].name, name)
    assert_eq(results[0].host, host)
    assert_eq(results[0].server_id, Some(id))
  }
  let addr = @socket.Addr::parse("192.0.2.201:23456")
  for invalid in [id + "x", "", "bad\nid"] {
    assert_true(
      (Some(service_for(name, addr, true, server_id=invalid)) catch {
        _ => None
      })
      is None,
    )
  }
}

///|
test "a passive speaker is discoverable without impersonating a sender" {
  let peer = @socket.Addr::parse("192.0.2.18:5353")
  let endpoint = service_for(
    "Office",
    @socket.Addr::parse("192.0.2.18:8929"),
    true,
    speaker=true,
    server_id="right-channel",
  )
  assert_true(endpoint.reply(query(), 42000) is None)
  let (wire, _) = endpoint.reply(query(speaker=true), 42000).unwrap()
  assert_true(answers(wire, peer).is_empty())
  let found = answers(wire, peer, speaker=true)
  assert_eq(found.length(), 1)
  assert_eq(found[0].server_id, Some("right-channel"))
  assert_eq(found[0].port, 8929)
  assert_eq(found[0].auth, "bearer")
}

///|
fn service_for(
  name : String,
  addr : @socket.Addr,
  bearer : Bool,
  speaker~ : Bool = false,
  server_id~ : String = "moonplay-local",
) -> Service raise {
  guard !addr.is_ipv6() else { fail("expected IPv4") }
  Service::new(name, addr.ip(), addr.port(), bearer, server_id~, speaker~)
}

///|
fn answers(
  data : Bytes,
  sender : @socket.Addr,
  speaker~ : Bool = false,
) -> Array[Endpoint] raise {
  parse_reply(data, sender.ip(), sender.port(), speaker~)
}
