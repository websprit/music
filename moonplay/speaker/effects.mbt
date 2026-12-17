///|
fn Player::configure_eq(self : Player, spec : Json, rate : Int32) -> Unit raise {
  self.eq = if (spec is Object(fields) && fields.is_empty()) ||
    spec is { "enabled": false, .. } {
    None
  } else {
    Some(@dsp.Processor::new(spec, rate, room_eq=true))
  }
  self.room_eq = spec
}

///|
fn Player::equalize(
  self : Player,
  frame : @core.Frame,
  bits : Int32,
) -> @core.Frame {
  guard self.eq is Some(eq) else { return frame }
  let width = bits / 8
  let shift = 24 - bits
  let samples = Array::makei(frame.payload.length() / width, i => {
    @render.read_sample(frame.payload, i * width, width) << shift
  })
  let out = @buffer.Buffer(capacity=frame.payload.length())
  for n in eq.process(samples) {
    @render.write_sample(out, (n >> shift).to_double(), width)
  }
  { ..frame, payload: out.to_bytes()[:], }
}
