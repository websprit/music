///|
test "pause excludes the 600 ms lead, play resumes from that sample and stop rewinds" {
  let t = Timeline::new(44100, 441000L)
  t.epoch = Some(50000L)
  assert_eq(t.position(649999L), 0L)
  assert_eq(t.position(850000L), 8820L)
  assert_true(t.apply(Pause, 850000L))
  assert_false(t.apply(Pause, 950000L))
  assert_eq(t.position_ms(5000000L), 200L)
  assert_true(t.apply(Play, 6000000L))
  t.epoch = Some(6000000L)
  assert_false(t.apply(Play, 6900000L))
  assert_eq(t.position_ms(6900000L), 500L)
  assert_true(t.apply(Stop, 7100000L))
  assert_eq(t.position_ms(8200000L), 0L)
  assert_true(t.state == Stopped)
}

///|
test "seek uses the live position and clamps both signs before adding" {
  let t = Timeline::new(44100, 88200L)
  t.epoch = Some(0L)
  assert_true(t.apply(Seek(-15L, true), 1600000L))
  assert_eq(t.position_ms(1600000L), 985L)
  assert_true(t.apply(Seek(9223372036854775807L, true), 1600000L))
  assert_eq(t.position_ms(1600000L), 2000L)
  assert_true(t.apply(Seek(-9223372036854775808L, true), 1600000L))
  assert_eq(t.position_ms(1600000L), 0L)
  assert_true(t.apply(Seek(333L, false), 1600000L))
  assert_eq(t.position_ms(1600000L), 333L)
  let tone = Timeline::new(48000, 0L)
  assert_true(
    (Some(tone.apply(Seek(1L, false), 0L)) catch { _ => None }) is None,
  )
  assert_eq(tone.generation, 0)
}

///|
test "seek invalidates queued audio and sends only stream/clear, pause ends and play restarts" {
  let r = test_room()
  let p = Player::new({
    id: "one",
    name: "one",
    capacity: 0,
    format: test_pcm(),
  })
  r.players["one"] = p
  r.publish(0L, 600000L, Array::make(1920, 0))
  assert_true(p.tracker.bytes > 0)
  r.apply(Seek(100L, false), 100L)
  assert_eq(p.tracker.bytes, 0)
  assert_true(p.out.try_get() is Some(Audio(_, _, g)) && p.generation != g)
  let next = () => {
    guard p.out.try_get() is Some(Text(text)) else {
      fail("expected lifecycle message")
    }
    @core.Message::decode(text).kind
  }
  assert_eq(next(), "stream/clear")
  assert_true(p.out.try_get() is None)
  r.apply(Pause, 200L)
  assert_eq(next(), "group/update")
  assert_eq(next(), "stream/clear")
  assert_eq(next(), "stream/end")
  r.apply(Play, 300L)
  assert_eq(next(), "group/update")
  assert_eq(next(), "stream/start")
  r.apply(Play, 400L)
  assert_true(p.out.try_get() is None)
}
