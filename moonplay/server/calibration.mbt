///|
priv struct Calibration {
  token : String
  ids : Array[String]
  delays : Array[Int32]
  sessions : Array[(SessionMarker, Int32)]
  plan : Json
  report : Json
  suggestions : Array[Int32]
  applied : Bool
}

///|
fn Calibration::response(self : Calibration, op : String) -> Json {
  if op == "start" {
    self.plan
  } else {
    self.report
  }
}

///|
fn Room::participants(self : Room) -> Array[String] {
  ordered_ids(self.players).filter(id => {
    let p = self.players.get(id).unwrap()
    p.audio() && !p.closed && p.available && p.supports(AcousticDelay(0))
  })
}

///|
fn Calibration::valid(self : Calibration, room : Room) -> Bool {
  if room.participants() != self.ids {
    return false
  }
  for index, id in self.ids {
    let (session, changes) = self.sessions[index]
    guard room.players.get(id) is Some(p) &&
      physical_equal(session, p.session) &&
      changes == session.changes &&
      p.acoustic_delay_us == self.delays[index] else {
      return false
    }
  }
  true
}

///|
fn Room::plan(self : Room) -> Calibration raise {
  let ids = self.participants()
  guard ids.length() >= 2 && ids.length() <= 16 else {
    fail("need 2 to 16 available players")
  }
  let token = @transport.now_us().to_string()
  let slots : Array[Json] = []
  let speakers : Array[Json] = []
  let delays = []
  for i in 0..<=ids.length() {
    let id = ids[i % ids.length()]
    let p = self.players.get(id).unwrap()
    if i < ids.length() {
      delays.push(p.acoustic_delay_us)
      speakers.push({
        "speaker_id": Json(id),
        "speaker_name": Json(p.name),
        "current_acoustic_delay_us": Json(p.acoustic_delay_us),
      })
    }
    slots.push({
      "speaker_id": Json(id),
      "slot_index": Json(i),
      "is_tail_anchor": Json(i == ids.length()),
      "offset_ms": Json(600 + i * 1200),
    })
  }
  let plan : Json = {
    "session_id": Json(token),
    "group_id": Json(self.id),
    "sample_rate": 48000,
    "slot_spacing_ms": 1200,
    "probe_duration_ms": 150,
    "total_duration_ms": Json(1550 + ids.length() * 1200),
    "speakers": Json::array(speakers),
    "slots": Json::array(slots),
  }
  let sessions = ids.map(id => {
    let p = self.players.get(id).unwrap()
    (p.session, p.session.changes)
  })
  {
    token,
    ids,
    delays,
    plan,
    sessions,
    report: Json::null(),
    suggestions: [],
    applied: false,
  }
}

///|
async fn Calibration::analyze(
  self : Calibration,
  room : Room,
  wav : Bytes,
) -> Calibration {
  guard self.valid(room) else { raise StaleCalibration }
  let (rate, signal) = recording_samples(wav)
  let sweep = probe_samples(rate)
  let step = rate * 12 / 10
  let n = self.ids.length()
  // A recording begun at request time also includes the transport lead
  // and driver latency. Keep the search before the next scheduled slot.
  let head = arrival(signal, sweep, rate, rate * 9 / 10, rate * 86 / 100)
  let tail = arrival(
    signal,
    sweep,
    rate,
    head.sample.round().to_int() + n * step,
    rate / 3,
  )
  let ratio = (tail.sample - head.sample) / (n * step).to_double()
  let ppm = (ratio - 1.0) * 1000000.0
  let mut ok = ppm.abs() <= 5000.0 && head.snr >= 18.0 && tail.snr >= 18.0
  let offsets = [0]
  let levels = [head.snr.min(tail.snr)]
  for i in 1..<n {
    let expected = head.sample + (step * i).to_double() * ratio
    let hit = arrival(
      signal,
      sweep,
      rate,
      expected.round().to_int(),
      rate * 45 / 100,
    )
    offsets.push(
      ((hit.sample - expected) * 1000000.0 / (rate.to_double() * ratio))
      .round()
      .to_int(),
    )
    levels.push(hit.snr)
    if hit.snr < 18.0 {
      ok = false
    }
  }
  // A disconnect, a lost focus event or a handoff can occur while the
  // microphone recording is decoded and correlated.
  guard self.valid(room) else { raise StaleCalibration }
  let totals = Array::makei(n, i => self.delays[i] + offsets[i])
  let base = totals.fold(init=totals[0], (a, b) => a.min(b))
  let results : Array[Json] = []
  let suggestions = []
  for i, id in self.ids {
    let delay = totals[i] - base
    guard room.players.get(id) is Some(p) &&
      !p.closed &&
      p.acoustic_delay_us == self.delays[i] else {
      raise StaleCalibration
    }
    let quality = delay <= 1000000 && levels[i] >= 18.0
    if !quality {
      ok = false
    }
    suggestions.push(delay)
    results.push({
      "speaker_id": Json(id),
      "speaker_name": Json(p.name),
      "measured_offset_ms": Json(offsets[i].to_double() / 1000.0),
      "measured_offset_us": Json(offsets[i]),
      "snr_db": Json(levels[i]),
      "quality_ok": Json(quality),
      "current_acoustic_delay_us": Json(self.delays[i]),
      "suggested_acoustic_delay_us": Json(delay),
    })
  }
  let report : Json = {
    "session_id": Json(self.token),
    "group_id": Json(room.id),
    "recording_sample_rate": Json(rate),
    "recording_duration_ms": Json(signal.length() * 1000 / rate),
    "estimated_mic_clock_ppm": Json(ppm),
    "anchor_start_snr_db": Json(head.snr),
    "anchor_end_snr_db": Json(tail.snr),
    "quality_passed": Json(ok),
    "speakers": Json::array(results),
  }
  { ..self, report, suggestions: if ok { suggestions } else { [] }, }
}

///|
async fn Multiroom::prepare_calibration(
  self : Multiroom,
  next : Multiroom,
  id : String,
  op : String,
  value : Json,
  group : @async.TaskGroup[Unit],
) -> (Int64) -> Unit {
  let room = self.lookup(id)
  if op == "start" {
    if room.measuring {
      raise BusyRoom
    }
    let plan = room.plan()
    return _ => {
      room.calibration = Some(plan)
      room.begin_probe(plan.ids, group)
    }
  }
  guard value is { "session_id": String(key), .. } &&
    room.calibration is Some(c) &&
    c.token == key &&
    !c.applied else {
    raise StaleCalibration
  }
  if op == "analyze" {
    guard value is { "audio_base64": String(data), .. } else {
      fail("missing recording")
    }
    let result = c.analyze(room, @base64.decode(data))
    return _ => room.calibration = Some(result)
  }
  guard op == "apply" &&
    c.valid(room) &&
    c.suggestions.length() == c.ids.length() else {
    raise StaleCalibration
  }
  let commands = []
  for i, device in c.ids {
    guard room.players.get(device) is Some(p) &&
      p.available &&
      p.acoustic_delay_us == c.delays[i] else {
      raise StaleCalibration
    }
    commands.push(
      self.prepare_device(next, device, AcousticDelay(c.suggestions[i])),
    )
  }
  sent => {
    room.calibration = Some({ ..c, applied: true, })
    for cmd in commands {
      cmd(sent)
    }
  }
}
