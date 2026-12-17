///|
extern "c" fn raw_clock() -> Int64 = "moonplay_monotonic_us"

///|
pub fn now_us() -> Int64 raise {
  let us = raw_clock()
  guard us >= 0 else { fail("monotonic clock unavailable") }
  us
}

///|
pub(all) enum Incoming {
  Control(@core.Message)
  Binary(@core.Frame)
}

///|
/// Bound the entire reassembled message, including fragmented WebSocket frames.
pub async fn receive(ws : @websocket.Conn, artwork~ : Bool = false) -> Incoming {
  let msg = ws.recv()
  let limit = if artwork && msg.kind is Binary {
    4194304 + 9
  } else {
    256 * 1024
  }
  let out = @buffer.Buffer()
  while msg.read_some(max_len=limit + 1 - out.length()) is Some(chunk) {
    out.write_bytesview(chunk)
    guard out.length() <= limit else { fail("WebSocket message too large") }
  }
  let bytes = out.to_bytes()
  guard bytes.length() <= 256 * 1024 || (bytes[0] >= 8 && bytes[0] <= 11) else {
    fail("oversized non-artwork message")
  }
  match msg.kind {
    Text => Control(@core.Message::decode(@utf8.decode(bytes)))
    Binary => Binary(@core.Frame::decode(bytes))
  }
}
