///|
/// Signed 24-bit domain. Each biquad has independent channel memories.
priv struct Section {
  b0 : Double
  b1 : Double
  b2 : Double
  a1 : Double
  a2 : Double
  z1 : Array[Double]
  z2 : Array[Double]
}

///|
fn Section::tick(self : Section, channel : Int32, x : Double) -> Double {
  let y = x * self.b0 + self.z1[channel]
  self.z1[channel] = x * self.b1 - y * self.a1 + self.z2[channel]
  self.z2[channel] = x * self.b2 - y * self.a2
  y
}

///|
/// RBJ peaking, shelf and pass filters normalized by a0.
fn design(
  kind : String,
  hz : Double,
  db : Double,
  q : Double,
  rate : Int32,
) -> Section raise {
  let w = 2.0 * @math.PI * (hz / rate.to_double()).min(0.49)
  let c = @math.cos(w)
  let a = @math.pow(10.0, db / 40.0)
  let alpha = @math.sin(w) / (2.0 * q)
  let k = 2.0 * a.sqrt() * alpha
  let p = a + 1.0
  let m = a - 1.0
  let (b0, b1, b2, a0, a1, a2) = match kind {
    "peaking" =>
      (
        1.0 + alpha * a,
        -2.0 * c,
        1.0 - alpha * a,
        1.0 + alpha / a,
        -2.0 * c,
        1.0 - alpha / a,
      )
    "low_shelf" =>
      (
        a * (p - m * c + k),
        2.0 * a * (m - p * c),
        a * (p - m * c - k),
        p + m * c + k,
        -2.0 * (m + p * c),
        p + m * c - k,
      )
    "high_shelf" =>
      (
        a * (p + m * c + k),
        -2.0 * a * (m + p * c),
        a * (p + m * c - k),
        p - m * c + k,
        2.0 * (m - p * c),
        p - m * c - k,
      )
    "low_pass" =>
      (
        (1.0 - c) * 0.5,
        1.0 - c,
        (1.0 - c) * 0.5,
        1.0 + alpha,
        -2.0 * c,
        1.0 - alpha,
      )
    "high_pass" =>
      (
        (1.0 + c) * 0.5,
        -1.0 - c,
        (1.0 + c) * 0.5,
        1.0 + alpha,
        -2.0 * c,
        1.0 - alpha,
      )
    _ => fail("unknown filter type")
  }
  {
    b0: b0 / a0,
    b1: b1 / a0,
    b2: b2 / a0,
    a1: a1 / a0,
    a2: a2 / a0,
    z1: [0.0, 0.0],
    z2: [0.0, 0.0],
  }
}

///|
fn number(
  fields : Map[String, Json],
  key : String,
  low : Double,
  high : Double,
  default_value~ : Double = 0.0,
) -> Double raise {
  let v : Double = @json.from_json(
    fields.get_or_default(key, Json(default_value)),
  )
  guard v >= low && v <= high else { fail("invalid \{key}") }
  v
}

///|
pub struct Processor {
  priv filters : Array[Section]
  priv gain : Double
  priv normalize : Bool
  priv limit : Bool
  priv release : Double
  priv mut envelope : Double
  crossfade_ms : Int32
}

///|
/// Construct a group DSP chain or a device EQ. Invalid and unknown fields
/// are rejected before any audio state is touched.
pub fn Processor::new(
  spec : Json,
  rate : Int32,
  room_eq~ : Bool = false,
) -> Processor raise {
  guard rate >= 8000 && rate <= 384000 && spec is Object(fields) else {
    fail("invalid audio profile")
  }
  for key, _ in fields {
    guard key == "preamp_db" ||
      (room_eq && key is ("enabled" | "bands")) ||
      (
        !room_eq &&
        key
        is ("gain_db"
        | "eq"
        | "peq_bands"
        | "limiter_enabled"
        | "loudness_normalization"
        | "crossfade_ms")
      ) else {
      fail("unknown DSP property")
    }
  }
  let enabled : Bool = @json.from_json(fields.get_or_default("enabled", true))
  let crossfade_ms : Int32 = @json.from_json(
    fields.get_or_default("crossfade_ms", 0),
  )
  guard crossfade_ms >= 0 && crossfade_ms <= 10000 else {
    fail("invalid fade length")
  }
  let db = number(fields, "gain_db", -24.0, 12.0) +
    number(fields, "preamp_db", -24.0, 12.0)
  let filters = []
  if fields.get("eq") is Some(eq) {
    guard eq is Object(bands) else { fail("invalid EQ") }
    for key, _ in bands {
      let (kind, hz) = match key {
        "low_db" => ("low_shelf", 120.0)
        "mid_db" => ("peaking", 1000.0)
        "high_db" => ("high_shelf", 4000.0)
        _ => fail("unknown EQ band")
      }
      let level = number(bands, key, -12.0, 12.0)
      if level != 0.0 {
        filters.push(design(kind, hz, level, 0.7071067811865476, rate))
      }
    }
  }
  let key = if room_eq { "bands" } else { "peq_bands" }
  guard fields.get_or_default(key, []) is Array(list) && list.length() <= 16 else {
    fail("expected at most 16 filters")
  }
  for item in list {
    guard item is Object(b) else { fail("expected PEQ band") }
    for k, _ in b {
      guard k is ("freq_hz" | "q" | "gain_db" | "enabled" | "type") else {
        fail("unknown PEQ property")
      }
    }
    let hz = number(b, "freq_hz", 20.0, 20000.0)
    let gain = number(b, "gain_db", -24.0, 12.0)
    let q = number(b, "q", 0.1, 20.0, default_value=0.7071067811865476)
    let active : Bool = @json.from_json(b.get_or_default("enabled", true))
    let kind : String = @json.from_json(b.get_or_default("type", "peaking"))
    let section = design(kind, hz, gain, q, rate)
    if active && (gain != 0.0 || kind is ("low_pass" | "high_pass")) {
      filters.push(section)
    }
  }
  let normalize : Bool = @json.from_json(
    fields.get_or_default("loudness_normalization", false),
  )
  let limit : Bool = @json.from_json(
    fields.get_or_default(
      "limiter_enabled",
      Json(db != 0.0 || normalize || !filters.is_empty()),
    ),
  )
  {
    filters: if enabled {
      filters
    } else {
      []
    },
    gain: if enabled {
      @math.pow(10.0, db / 20.0)
    } else {
      1.0
    },
    normalize: enabled && normalize,
    limit: enabled && limit,
    release: @math.exp(-20.0 / rate.to_double()),
    envelope: 1.0,
    crossfade_ms,
  }
}

///|
/// A gain of zero dB with all filters disabled returns the original array.
pub fn Processor::process(
  self : Processor,
  pcm : Array[Int32],
  gain_db~ : Double = 0.0,
) -> Array[Int32] {
  let scale = if self.normalize && !gain_db.is_nan() {
    self.gain * @math.pow(10.0, gain_db.clamp(min=-60.0, max=30.0) / 20.0)
  } else {
    self.gain
  }
  if scale == 1.0 && self.filters.is_empty() && !self.limit {
    return pcm
  }
  let out = pcm.copy()
  for i in 0..<(pcm.length() / 2) {
    let mut left = pcm[2 * i].to_double()
    let mut right = pcm[2 * i + 1].to_double()
    for f in self.filters {
      left = f.tick(0, left)
      right = f.tick(1, right)
    }
    left *= scale
    right *= scale
    if self.limit {
      let target = (8262774.0 / left.abs().max(right.abs()).max(1.0)).min(1.0)
      self.envelope = target.min(1.0 - self.release * (1.0 - self.envelope))
      left *= self.envelope
      right *= self.envelope
    }
    out[2 * i] = left.round().clamp(min=-8388608.0, max=8388607.0).to_int()
    out[2 * i + 1] = right.round().clamp(min=-8388608.0, max=8388607.0).to_int()
  }
  out
}
