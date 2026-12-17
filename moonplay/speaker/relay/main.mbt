///|
/// A master speaker can share its radio, Bluetooth decoder or a pipe with
/// other speakers. Feed its own renderer through a local speaker connection
/// to use the same group clock, delay calibration and channel mapping.
priv struct Bridge {
  pending : @queue.Queue[Bytes]
  replies : @aqueue.Queue[Json]
  mut ended : Bool
}

///|
async fn Bridge::request(
  self : Bridge,
  header : Json,
  samples? : Bytes,
) -> Json {
  let line = @utf8.encode(header.stringify())
  self.pending.push(
    if samples is Some(data) {
      line + b"\n" + data
    } else {
      line
    },
  )
  let reply = @async.with_timeout(8000, () => self.replies.get())
  guard reply is { "status": 200, "body": body, .. } else {
    fail("relay request failed: \{reply.stringify()}")
  }
  body
}

///|
/// Accept complete little-endian stereo 48 kHz S16 frames, up to 384 KiB per
/// read. Return None at end of stream. Backpressure propagates to the caller.
pub async fn run(
  read : async () -> Bytes?,
  port~ : Int32 = 0,
  udp_port~ : Int32 = 0,
  bind_ip~ : String = "127.0.0.1",
  server_id~ : String = "moonplay-relay",
  name~ : String = "moonplay relay",
  control_token? : String,
  device_token? : String,
  discovery_name? : String,
  pair? : (String, String),
  on_ready~ : async (@server.Listening) -> Unit = _ => (),
) -> Json {
  let link : Bridge = {
    pending: @queue.Queue([]),
    replies: @aqueue.Queue(kind=Blocking(1)),
    ended: false,
  }
  let host : @server.LocalControl = {
    poll: () => link.pending.pop(),
    on_event: message => {
      match message {
        { "type": "reply", .. } =>
          ignore(link.replies.try_put(message) catch { _ => false })
        { "type": "track.ended", "group_id": "default", .. } =>
          link.ended = true
        _ => ()
      }
    },
  }
  let mut address = None
  let mut final_status = Json::null()
  @server.run(
    bind_ip~,
    port~,
    udp_port~,
    server_id~,
    name~,
    control_token?,
    device_token?,
    discovery_name?,
    control=host,
    on_ready=addr => address = Some(addr),
    await_stop=() => {
      let target = "/api/v1/groups/default"
      if pair is Some((left, right)) {
        ignore(
          link.request({
            "method": "PUT",
            "path": Json(target + "/members"),
            "body": { "members": [Json(left), Json(right)] },
          }),
        )
        ignore(
          link.request({
            "method": "PUT",
            "path": Json(target + "/stereo-pair"),
            "body": {
              "left_speaker_id": Json(left),
              "right_speaker_id": Json(right),
            },
          }),
        )
      }
      let started = link.request({
        "method": "PATCH",
        "path": Json(target),
        "body": {
          "source": {
            "kind": "pcm",
            "uri": "live",
            "sample_rate": 48000,
            "channels": 2,
            "bit_depth": 16,
            "overflow": "wait",
            "timeout_ms": 5000,
          },
          "playback_state": "playing",
        },
      })
      guard started
        is {
          "snapshot": {
            "groups": {
              "default": { "live": { "stream_id": String(token), .. }, .. },
              ..
            },
            ..
          },
          ..
        } else {
        fail("missing live stream id")
      }
      on_ready(address.unwrap())
      // Start the first packet only after both channels have had time to
      // announce their latencies. A reconnect does not restart the producer.
      for ;; {
        let state = link.request({ "method": "GET", "path": "/api/v1/snapshot" })
        guard state is { "speakers": Object(speakers), .. } else {
          fail("missing speakers")
        }
        let online = fn(key) {
          speakers.get(key)
          is Some(
            {
              "group_id": "default",
              "online": True,
              "available": True,
              "roles": Array(roles),
              ..
            },
          ) &&
          roles.contains("player@v1")
        }
        if pair is Some((l, r)) {
          if online(l) && online(r) {
            break
          }
        } else if speakers.keys().any(online) {
          break
        }
        @async.sleep(80)
      }
      @async.sleep(120)
      let header : Json = {
        "method": "POST",
        "path": Json(target + "/pcm/push"),
        "stream_id": Json(token),
      }
      while read() is Some(data) {
        guard data.length() > 0 &&
          data.length() <= 384000 &&
          data.length() % 4 == 0 else {
          fail("invalid stereo PCM block")
        }
        final_status = link.request(header, samples=data)
      }
      ignore(
        link.request({
          "method": "POST",
          "path": Json(target + "/control"),
          "body": { "command": "end", "stream_id": Json(token) },
        }),
      )
      @async.with_timeout(8000, () => {
        while !link.ended {
          @async.sleep(10)
        }
      })
      @async.sleep(80)
    },
  )
  final_status
}
