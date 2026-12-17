///|
fn test_pipe(policy : String) -> (Multiroom, LiveInput) raise {
  let m = Multiroom::new(None, @transport.now_us())
  let live = LiveInput::new({
    "sample_rate": 8000,
    "channels": 1,
    "overflow": Json(policy),
    "timeout_ms": 25,
  })
  m.default_room.select({ ..Track::initial(None), live: Some(live), })
  (m, live)
}

///|
async test "frame-aligned backpressure keeps either the newest or the oldest PCM" {
  for policy in ["reject", "wait", "drop_oldest", "drop_newest"] {
    let (m, live) = test_pipe(policy)
    async fn send(b : Bytes) -> Int32 {
      m.accept_live("default", Some(live.serial), b).0
    }
    assert_eq(send(Bytes::make(31998, 0x11)), 200)
    assert_eq(send(b"abc"), 400)
    let result = send(b"\x22\x22\x33\x33")
    assert_eq(live.overflows, 1)
    match policy {
      "reject" => {
        assert_eq(result, 429)
        assert_eq(live.buffered, 31998)
      }
      "wait" => {
        assert_eq(result, 429)
        assert_eq(live.timeouts, 1)
      }
      "drop_oldest" => {
        assert_eq(result, 200)
        assert_eq(live.dropped, 1L)
        assert_eq(live.buffered, 32000)
        for _ in 0..<99 {
          ignore(live.chunk())
        }
        let last = live.chunk()
        assert_eq(last[316], 0x222200)
        assert_eq(last[319], 0x333300)
        assert_eq(send(Bytes::make(32000, 0) + b"\x01\x00"), 200)
        assert_eq(live.buffered, 32000)
        assert_eq(live.dropped, 2L)
      }
      _ => {
        assert_eq(result, 200)
        assert_eq(live.buffered, 31998)
        assert_eq(live.dropped, 2L)
      }
    }
  }
}

///|
async test "flush, stream replacement and end invalidate blocked writes" {
  for op in ["flush", "replace", "end", "consume"] {
    let (m, live) = test_pipe("wait")
    async fn send(b : Bytes) -> Int32 {
      m.accept_live("default", Some(live.serial), b).0
    }
    assert_eq(send(Bytes::make(32000, 0x11)), 200)
    @async.with_task_group() <| group => {
      group.spawn_bg(() => {
        while !live.waiting {
          @async.sleep(1)
        }
        assert_eq(send(b"AB"), 429)
        match op {
          "flush" => live.flush()
          "replace" => m.default_room.select(Track::initial(None))
          "end" => live.finished = true
          _ => ignore(live.chunk())
        }
      })
      assert_eq(send(b"CD"), if op == "consume" { 200 } else { 409 })
    }
    assert_false(live.waiting)
    if op == "flush" {
      assert_eq(live.buffered, 0)
    }
  }
}

///|
async test "idle timeouts close only the producer, preserving the queue for drain" {
  let live = LiveInput::new({ "idle_timeout_ms": 50 })
  live.expire(live.last + 49999L)
  assert_false(live.finished)
  live.expire(live.last + 50000L)
  live.expire(live.last + 100000L)
  assert_true(live.expired && live.finished)
  assert_eq(live.timeouts, 1)
}

///|
async test "external progress and cover update together and preserve the live producer" {
  let (m, live) = test_pipe("reject")
  let art = b"\xff\xd8\xff\xc0\x00\x07\x08\x00\x14\x00\x28"
  @async.with_task_group() <| group => {
    let data : Json = {
      "metadata": { "title": "Stream" },
      "progress": { "position_ms": 2100, "duration_ms": 5200 },
      "artwork_base64": Json(@base64.encode(art)),
    }
    ignore(m.change(Update("default"), data, None, group))
    let room = m.default_room
    assert_eq(room.track.artwork.unwrap().data, art)
    assert_eq(room.track.live.unwrap().serial, live.serial)
    assert_eq(room.progress(0L), (2100L, 5200L))
    room.timeline.epoch = Some(0L)
    assert_eq(room.progress(LEAD_US + 1000000L), (3100L, 5200L))
    assert_eq(room.progress(LEAD_US + 5000000L), (5200L, 5200L))
    ignore(
      m.change(
        Update("default"),
        { "artwork_base64": null, "progress": null },
        None,
        group,
      ),
    )
    assert_true(room.track.artwork is None && room.track.progress is None)
  }
}
