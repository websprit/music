///|
/// Parse a Room EQ Wizard text export. Ignore the descriptive header.
pub fn parse_rew(text : String) -> Json raise {
  let filters : Array[Json] = []
  let mut preamp = 0.0
  for line in text.split("\n") {
    let items = line.trim().split(" ").filter(x => !x.is_empty()).to_array()
    if items is ["Preamp:", v, ..] {
      preamp = @string.parse_double(v)
    }
    if items is ["Filter", _, status, mode, ..] {
      if status == "OFF" {
        continue
      }
      guard status == "ON" else { fail("expected ON or OFF") }
      let kind = match mode {
        "PK" | "PEQ" => "peaking"
        "LS" | "LSC" => "low_shelf"
        "HS" | "HSC" => "high_shelf"
        "LP" | "LPQ" => "low_pass"
        "HP" | "HPQ" => "high_pass"
        _ => fail("unsupported REW filter")
      }
      let fields : Map[String, Json] = { "type": Json(kind) }
      for i in 4..<(items.length() - 1) {
        let key = match items[i] {
          "Fc" => "freq_hz"
          "Gain" => "gain_db"
          "Q" => "q"
          _ => continue
        }
        fields[key] = Json(@string.parse_double(items[i + 1]))
      }
      guard fields.contains("freq_hz") &&
        (fields.contains("gain_db") || kind is ("low_pass" | "high_pass")) else {
        fail("incomplete REW filter")
      }
      filters.push(Json::object(fields))
    }
  }
  guard !filters.is_empty() else { fail("no active filters") }
  let spec : Json = {
    "enabled": true,
    "preamp_db": Json(preamp),
    "bands": Json::array(filters),
  }
  ignore(Processor::new(spec, 48000, room_eq=true))
  spec
}
