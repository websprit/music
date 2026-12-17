///|
test "only loopback sockets allow unauthenticated operation" {
  let loopback = @socket.Addr::parse("127.0.0.1:8927")
  let external = @socket.Addr::parse("0.0.0.0:8928")
  let open = Access::new(loopback, loopback, None, None)
  assert_true(@transport.matches_header(open.control, None))
  for
    (http, udp) in [
      (loopback, external),
      (external, loopback),
      (external, external),
    ] {
    let result = Some(Access::new(http, udp, None, Some("device"))) catch {
      _ => None
    }
    assert_true(result is None)
    let access = Access::new(http, udp, Some("shared"), None)
    assert_false(@transport.matches_header(access.control, None))
    assert_false(
      @transport.matches_header(access.control, Some("Bearer shAred")),
    )
    assert_true(@transport.matches_header(access.device, Some("Bearer shared")))
  }
  for token in ["", "bad\r\nheader", "a b"] {
    assert_true(
      (Some(Access::new(loopback, loopback, Some(token), None)) catch {
        _ => None
      })
      is None,
    )
  }
}

///|
test "only the connected speaker address may refresh its UDP heartbeat" {
  let room = test_room()
  let peer = @socket.Addr::parse("127.0.0.1:35000")
  let speaker = Player::new(
    { id: "gate", name: "gate", format: test_pcm(), capacity: 0, },
    peer~,
  )
  room.players["gate"] = speaker
  let msg : @core.SyncPacket = {
    flags: @core.HEARTBEAT,
    seq: 1U,
    device_hash: speaker.hash,
    t1_us: 100L,
    t2_us: 0L,
    t3_us: 0L,
  }
  let other = @socket.Addr::parse("127.0.0.2:35000")
  let same = @socket.Addr::parse("127.0.0.1:35001")
  assert_true(room.accept_probe(msg.encode(), 200L, peer=other) is None)
  assert_true(speaker.last_udp is None)
  assert_true(room.accept_probe(msg.encode(), 300L, peer=same) is Some(_))
  assert_eq(speaker.last_udp, Some(300L))
  room.players.clear()
  assert_true(room.accept_probe(msg.encode(), 400L, peer=same) is None)
}

///|
test "IXWebSocket native ws origin matches the exact authority on upgrades only" {
  let request : @http.Request = {
    meth: Get,
    path: "/moonplay",
    headers: { "Host": "127.0.0.1:8927", "Origin": "ws://127.0.0.1:8927" },
  }
  assert_true(same_origin(request))
  assert_false(same_origin({ ..request, path: "/api/v1/snapshot", }))
  request.headers["Origin"] = "ws://127.0.0.1:8926"
  assert_false(same_origin(request))
  request.headers["Origin"] = "https://other.invalid:8927"
  assert_false(same_origin(request))
}
