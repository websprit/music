///|
/// Default HTTP upgrade path for the moonplay speaker protocol.
pub const WS_PATH : String = "/moonplay"

///|
/// Keep omitted fields distinct from explicit nulls in partial role updates.
pub(all) struct Message {
  kind : String
  payload : Map[String, Json]
}

///|
pub fn Message::decode(text : StringView) -> Message raise {
  guard @json.parse(text, preserve_number_repr=true)
    is { "type": String(kind), "payload": Object(payload), .. } else {
    raise InvalidMessage("expected type and payload")
  }
  { kind, payload, }
}

///|
pub fn Message::encode(self : Message) -> String {
  let envelope : Json = {
    "type": Json::string(self.kind),
    "payload": Json::object(self.payload),
  }
  envelope.stringify()
}

///|
/// Int64.to_json() emits a quoted string. Protocol times must be JSON integers.
pub fn time_number(us : Int64) -> Json {
  Json::number(us.to_double(), repr=us.to_string())
}

///|
pub fn Message::time(self : Message, key : String) -> Int64 raise {
  match self.payload.get(key) {
    Some(Number(_, repr=Some(raw))) => @string.parse_int64(raw)
    // Locally constructed JSON values may have no spelling. Never accept a
    // rounded Double when a precise decimal representation would be needed.
    Some(Number(n, repr=None)) if n.abs() <= 9007199254740991.0 &&
      n == n.floor() => n.to_int64()
    _ => raise InvalidMessage(key)
  }
}

///|
pub fn normalize_channel_role(role : String) -> String? {
  let normalized = role.trim().to_owned().to_lower()
  match normalized {
    "left" | "right" | "mono" | "stereo" => Some(normalized)
    _ => None
  }
}
