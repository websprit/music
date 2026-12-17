///|
fn Room::prepare_dsp(self : Room, fields : Map[String, Json]) -> Unit raise {
  if fields.get("dsp") is Some(raw) {
    self.dsp_spec = raw
  }
  if self.dsp_spec is Object(spec) && spec.is_empty() {
    self.processor = None
  } else {
    self.processor = Some(@dsp.Processor::new(self.dsp_spec, self.rate))
  }
}

///|
fn Room::adopt_dsp(self : Room, draft : Room, smooth : Bool) -> Unit {
  self.fade_dsp = smooth && self.timeline.epoch is Some(_)
  self.prior_processor = if self.fade_dsp { self.processor } else { None }
  self.processor = draft.processor
  self.dsp_spec = draft.dsp_spec
}

///|
fn Room::process(self : Room, samples : Array[Int32]) -> Array[Int32] {
  let db = if self.track.metadata is { "replay_gain_db": Number(n, ..), .. } {
    n
  } else {
    0.0
  }
  let out = if self.processor is Some(p) {
    p.process(samples, gain_db=db)
  } else {
    samples
  }
  if !self.fade_dsp {
    return out
  }
  let old = if self.prior_processor is Some(p) {
    p.process(samples, gain_db=db)
  } else {
    samples
  }
  self.fade_dsp = false
  self.prior_processor = None
  let mixed = out.copy()
  let frames = self.rate / 100
  for i in 0..<(frames * 2).min(out.length()) {
    let t = (i / 2 + 1).to_double() / frames.to_double()
    mixed[i] = round_sample(
      (1.0 - t) * old[i].to_double() + t * out[i].to_double(),
    )
  }
  mixed
}

///|
fn Multiroom::eq_for(self : Multiroom, id : String) -> Json {
  self.equalizers.get_or_default(id, {
    "enabled": false,
    "preamp_db": 0,
    "bands": [],
  })
}

///|
fn Player::supports_eq(self : Player) -> Bool {
  self.audio() &&
  (
    self.supported is None ||
    (self.supported is Some(names) && names.contains("set_room_eq"))
  )
}

///|
fn Player::send_eq(self : Player, spec : Json) -> Unit {
  if self.supports_eq() {
    self.send_control({
      kind: "server/command",
      payload: { "player": { "command": "set_room_eq", "room_eq": spec } },
    })
  }
}

///|
fn Multiroom::prepare_eq(
  self : Multiroom,
  next : Multiroom,
  id : String,
  value : Json,
  clear : Bool,
) -> ((Int64) -> Unit) raise {
  if self.player(id) is Some(p) && !p.supports_eq() {
    raise UnsupportedCommand
  }
  if clear {
    next.equalizers.remove(id)
  } else {
    let eq = if value is { "rew_text": String(text), .. } &&
      @dsp.parse_rew(text) is Object(result) &&
      value is Object(overrides) {
      for k, v in overrides {
        if k != "rew_text" {
          result[k] = v
        }
      }
      Json::object(result)
    } else {
      value
    }
    ignore(@dsp.Processor::new(eq, 48000, room_eq=true))
    next.equalizers[id] = eq
  }
  _ => if self.player(id) is Some(p) { p.send_eq(self.eq_for(id)) }
}
