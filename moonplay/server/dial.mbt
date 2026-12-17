///|
/// A destination authorized by the owning app. A discovery record is never
/// sufficient to receive a credential or to add a trusted controller.
pub(all) struct SpeakerTarget {
  client_id : String
  host : String
  port : Int32
  token : String?
}

///|
fn SpeakerTarget::check(self : SpeakerTarget) -> Unit raise {
  ignore(validated_id(self.client_id))
  guard !self.host.is_empty() &&
    self.host
    .iter()
    .all(c => {
      c.is_ascii_alphabetic() ||
      c.is_ascii_digit() ||
      c is ('.' | '-' | '_' | ':' | '[' | ']')
    }) &&
    self.port > 0 &&
    self.port <= 65535 else {
    fail("invalid speaker target")
  }
  if self.token is Some(t) {
    ignore(@transport.bearer(t))
  }
}

///|
async fn Multiroom::dial(
  self : Multiroom,
  destination : SpeakerTarget,
  greeting : @core.Message,
  tasks : @async.TaskGroup[Unit],
) -> Unit {
  let mut delay = 250
  for ;; {
    let epoch = self.network_epoch
    let began = @async.now()
    if self.player(destination.client_id) is None {
      try {
        let (addr, ws) = @async.with_timeout(5000, () => {
          let addr = @socket.Addr::resolve(
            destination.host,
            port=destination.port,
          )
          guard !addr.is_multicast() else {
            fail("expected unicast speaker address")
          }
          if !is_local(addr) && destination.token is None {
            fail("remote speaker requires a token")
          }
          let url = "ws://\{addr}\{@core.WS_PATH}"
          let ws = match destination.token {
            Some(secret) =>
              @websocket.connect(url, headers={
                "Authorization": @transport.bearer(secret),
              })
            None => @websocket.connect(url)
          }
          (addr, ws)
        })
        defer ws.close()
        if epoch == self.network_epoch {
          self.session(
            ws,
            addr,
            greeting,
            tasks,
            expected_id=destination.client_id,
            authenticated=destination.token is Some(_),
          )
        }
      } catch {
        err => {
          if @async.is_being_cancelled() {
            raise err
          }
          if err is @websocket.HandshakeRejected(_, response) &&
            response.code is (401 | 403) {
            // Do not keep submitting a rejected credential.
            if self.events.notify is Some(cb) {
              cb({
                "type": "speaker.auth_failed",
                "speaker_id": Json(destination.client_id),
              })
            }
            return
          }
        }
      }
    }
    if @async.now() - began > 5000L {
      delay = 250
    }
    if epoch == self.network_epoch {
      ignore(@async.with_timeout_opt(delay, () => self.network_changed.wait()))
      delay = (delay * 2).min(8000)
    } else {
      delay = 250
    }
  }
}

///|
/// Sessions re-negotiate clocks and DNS after an interface handoff. A change
/// of the local bind address still needs a new listener in the owning app.
fn Multiroom::reconnect(self : Multiroom) -> Int32 {
  self.network_epoch += 1
  let mut count = 0
  for _, room in self.rooms {
    for _, player in room.players {
      if !player.closed {
        player.stop()
        count += 1
      }
    }
  }
  self.network_changed.broadcast()
  count
}
