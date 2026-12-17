///|
pub using @render {type DeviceAction}

///|
/// Integrate media keys, focus and display callbacks. poll must return None
/// when idle. Binary role payloads retain the sender's PTS.
pub(all) struct Device {
  name : String
  controller : Bool
  pause_on_loss : Bool
  poll : () -> DeviceAction?
  on_event : (@core.Message) -> Unit
  on_data : (@core.Frame) -> Unit
}

///|
fn Player::focus(self : Player, mode : String, db : Double) -> Unit raise {
  let output = self.output
  let was = output.lost
  let scale = @render.focus_gain(mode, db)
  if was != (mode == "lost") {
    self.clear()
  }
  output.set_focus(
    mode == "lost",
    scale,
    if self.format is Some(fmt) && self.started {
      fmt.sample_rate / 100
    } else {
      0
    },
  )
}

///|
async fn Player::poll_host(
  self : Player,
  ws : @websocket.Conn,
  on_format : async (@core.AudioFormat) -> Unit,
) -> Unit {
  guard self.host is Some(host) else { return }
  for _ in 0..<16 {
    guard (host.poll)() is Some(action) else { break }
    let message : Json = match action {
      Stop => {
        self.clear()
        self.queue.put(None)
        break
      }
      Focus(mode, db) => {
        let prev = self.output.lost
        if prev && mode != "lost" && self.request_focus is Some(_) {
          // Keep rejecting packets during asynchronous sink initialization.
          // A source change can replace the format while the callback yields.
          while self.format is Some(pcm) {
            on_format(pcm)
            if self.format == Some(pcm) {
              break
            }
          }
        }
        self.focus(mode, db)
        if prev || mode != "lost" || !host.pause_on_loss || !self.controls {
          continue
        }
        { "command": "pause" }
      }
      Local(command) => {
        let cmd = @core.PlayerCommand::decode(command.encode())
        self.output.command(
          cmd,
          if self.format is Some(fmt) && self.started {
            fmt.sample_rate
          } else {
            0
          },
        )
        continue
      }
      Media(value) => value
    }
    if !self.controls {
      (host.on_event)({
        kind: "client/error",
        payload: { "code": "controller_not_granted" },
      })
      continue
    }
    let request : @core.Message = {
      kind: "client/command",
      payload: { "controller": message },
    }
    ws.send_text(request.encode())
  }
}
