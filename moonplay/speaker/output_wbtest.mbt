///|
test "output preserves original stereo and duplicates the chosen channel at 16 and 24 bits" {
  let output = Output::new()
  let frame : @core.Frame = {
    kind: 4,
    timestamp_us: 1L,
    payload: b"\x00\x80\xff\x7f",
  }
  assert_true(output.render(frame, 16).payload == frame.payload)
  output.set_role("left", 0)
  assert_eq(output.render(frame, 16).payload.to_owned(), b"\x00\x80\x00\x80")
  output.set_role("right", 0)
  assert_eq(output.render(frame, 16).payload.to_owned(), b"\xff\x7f\xff\x7f")
  let more : @core.Frame = { ..frame, payload: b"\x01\x00\x80\xff\xff\x7f", }
  assert_eq(
    output.render(more, 24).payload.to_owned(),
    b"\xff\xff\x7f\xff\xff\x7f",
  )
  output.set_role("mono", 0)
  assert_eq(output.render(more, 24).payload.to_owned(), Bytes::make(6, 0))
}

///|
test "mute ramps in 10 ms, unmute retains volume, repeated zero stays silent" {
  let output = Output::new()
  let frame : @core.Frame = {
    kind: 4,
    timestamp_us: 1L,
    payload: b"\x40\x1f\x40\x1f",
  }
  output.command(Volume(25), 0)
  assert_eq(read_sample(output.render(frame, 16).payload, 0, 2), 1000)
  output.command(Mute(true), 48000)
  for i in 0..<480 {
    let value = read_sample(output.render(frame, 16).payload, 0, 2)
    assert_true((value - (1000 - (i + 1) * 1000 / 480)).abs() <= 1)
  }
  assert_eq(output.render(frame, 16).payload.to_owned(), Bytes::make(4, 0))
  output.command(Mute(false), 0)
  assert_eq(read_sample(output.render(frame, 16).payload, 0, 2), 1000)
  output.command(Volume(0), 0)
  assert_eq(output.render(frame, 16).payload.to_owned(), Bytes::make(4, 0))
}
