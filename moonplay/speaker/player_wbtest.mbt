///|
test "a seek invalidates queued and in-flight PCM and permits a backwards timestamp" {
  let p = Player::new()
  p.format = Some({
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
  })
  let frame : @core.Frame = { kind: 4, timestamp_us: 1000L, payload: b"1234", }
  p.enqueue(frame)
  p.enqueue(frame)
  p.enqueue({ ..frame, timestamp_us: 2000L, })
  assert_eq(p.out_of_order, 1)
  assert_eq(p.queue_overruns, 0)
  assert_eq(p.queued_bytes, 8)
  let old = p.queue.try_get().unwrap().unwrap()
  p.clear()
  assert_true(old.generation != p.generation)
  assert_true(p.queue.try_get() is None)
  assert_eq(p.queued_bytes, 0)
  p.enqueue({ ..frame, timestamp_us: 100L, })
  assert_eq(p.queued_bytes, 4)
  assert_eq(p.last_pts, Some(100L))
}

///|
test "only clear audio for the player role" {
  let msg : @core.Message = {
    kind: "stream/clear",
    payload: { "roles": ["artwork"] },
  }
  assert_false(for_player(msg))
  msg.payload["roles"] = ["player"]
  assert_true(for_player(msg))
  msg.payload["roles"] = []
  assert_true(for_player(msg))
  msg.payload.remove("roles")
  assert_true(for_player(msg))
}

///|
test "queue limit and out-of-order timestamps are counted independently" {
  let p = Player::new()
  p.format = Some({
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
  })
  for i in 0..<257 {
    p.enqueue({
      kind: @core.AUDIO_CHUNK,
      timestamp_us: i.to_int64() * 20000L,
      payload: b"1234",
    })
  }
  assert_eq(p.queue_overruns, 1)
  assert_eq(p.out_of_order, 0)
  assert_eq(p.queued_bytes, 1024)
  p.enqueue({ kind: @core.AUDIO_CHUNK, timestamp_us: 0L, payload: b"1234", })
  assert_eq(p.out_of_order, 1)
  assert_eq(p.queue_overruns, 1)
}

///|
async test "only file capture keeps complete ordered audio after its playout deadline" {
  for capture in [true, false] {
    let p = Player::new(keep_late=capture)
    p.format = Some({
      codec: "pcm",
      sample_rate: 48000,
      channels: 2,
      bit_depth: 16,
    })
    let now = @transport.now_us()
    ignore(
      p.sync.ws.update({ offset: 0L, received: now, rtt: 0L, error_bound: 50L, }),
    )
    p.enqueue({
      kind: @core.AUDIO_CHUNK,
      timestamp_us: now - 100000L,
      payload: Bytes::make(3840, 0x42)[:],
    })
    p.queue.put(None)
    let report = p.play(0, Progress::new(), (_, frame) => {
      assert_true(frame.payload == Bytes::make(3840, 0x42))
    })
    assert_true(report.max_late_us >= 100000L)
    assert_eq(report.chunks, if capture { 1 } else { 0 })
    assert_eq(report.late_kept, if capture { 1 } else { 0 })
    assert_eq(report.late, if capture { 0 } else { 1 })
    assert_eq(report.dropped, report.late)
  }
}

///|
async test "a completion racing a probe deadline stays latched after the waiter returns" {
  @async.with_timeout(3000, () => {
    for delay in [0, 1, 2] {
      for _ in 0..<25 {
        let signal = Completion::new()
        @async.with_task_group() <| group => {
          group.spawn_bg(() => {
            @async.sleep(delay)
            signal.finish()
          })
          ignore(signal.wait(1))
        }
        assert_true(signal.wait(0))
        assert_true(signal.wait(0))
      }
    }
  })
}

///|
test "an explicit receiver path is restricted to the configured host" {
  assert_true(valid_ws_path("/moonplay"))
  assert_true(valid_ws_path("/reference/player-v1"))
  for
    path in [
      "", "/", "bad", "/a//b", "/../other", "//remote", "/x?foo", "/foo\nx", "/x#tag",
      "/%2f",
    ] {
    assert_false(valid_ws_path(path))
  }
}
