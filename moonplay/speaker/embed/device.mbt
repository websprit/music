///|
#external
pub type Host

///|
extern "c" fn Host::bytes(self : Host, index : Int32) -> Bytes = "moonplay_rx_text"

///|
extern "c" fn Host::param(self : Host, index : Int32) -> Int32 = "moonplay_rx_param"

///|
extern "c" fn Host::poll(self : Host) -> Int64 = "moonplay_rx_poll"

///|
extern "c" fn Host::sense(self : Host, op : Int32) -> Int32 = "moonplay_rx_sense"

///|
#borrow(id, address)
extern "c" fn Host::accept(
  self : Host,
  id : Bytes,
  address : Bytes,
  port : Int32,
) -> Int32 = "moonplay_rx_accept"

///|
extern "c" fn Host::format(self : Host, rate : Int32, bits : Int32) -> Int32 = "moonplay_rx_format"

///|
#borrow(data)
extern "c" fn Host::audio(
  self : Host,
  kind : Int32,
  data : Bytes,
  pts : Int64,
) -> Int32 = "moonplay_rx_audio"

///|
#borrow(text)
extern "c" fn Host::event(self : Host, text : Bytes, error : Bool) -> Unit = "moonplay_rx_event"

///|
extern "c" fn Host::retry(self : Host, delay : Int32) -> Unit = "moonplay_rx_retry"

///|
fn Host::option(self : Host, i : Int32) -> String? raise {
  let data = self.bytes(i)
  if data.is_empty() {
    return None
  }
  let n = data.length() - 1
  guard data[n] == 0 else { fail("invalid string") }
  Some(@utf8.decode(data[:n], ignore_bom=false))
}

///|
fn Host::key(self : Host) -> @speaker.DeviceAction? {
  let packed = self.poll()
  @render.key((packed >> 32).to_int(), packed.to_int())
}

///|
fn Host::data(self : Host, frame : @core.Frame) -> Int32 {
  self.audio(frame.kind.to_int(), frame.payload.to_owned(), frame.timestamp_us)
}

///|
async fn Host::listen(self : Host) -> Unit {
  let device : @speaker.Device = {
    name: self.option(2).unwrap_or("moonplay Speaker"),
    controller: self.param(5) != 0,
    pause_on_loss: self.param(6) != 0,
    poll: () => self.key(),
    on_event: msg => self.event(@utf8.encode(msg.encode() + "\u0000"), false),
    on_data: frame => ignore(self.data(frame)),
  }
  let playout : @speaker.Playout? = if self.param(7) != 0 {
    Some({
      lead_us: self.param(8).to_int64(),
      queued_frames: () => {
        let n = self.sense(0)
        if n < 0 {
          None
        } else {
          Some(n)
        }
      },
      flush: () => ignore(self.sense(1)),
    })
  } else {
    None
  }
  @async.with_task_group() <| group => {
    if self.param(9) != 0 {
      group.spawn_bg(no_wait=true, () => {
        while self.sense(2) == 0 {
          @async.sleep(20)
        }
        group.return_immediately(())
      })
    }
    let host = self.option(0).unwrap()
    let auto_discovery : @speaker.AutoDiscovery? = if host == "auto" {
      Some({
        interface_ip: () => (self.option(9) catch { _ => None }).unwrap_or(""),
        name_filter: self.option(8),
        server_id: self.option(7),
        accept: if self.param(12) == 0 {
          None
        } else {
          Some(ep => {
            self.accept(
              @utf8.encode(ep.server_id.unwrap_or("") + "\u0000"),
              @utf8.encode(ep.host + "\u0000"),
              ep.port,
            ) >
            0
          })
        },
      })
    } else {
      None
    }
    let network_generation = if self.param(11) == 0 {
      None
    } else {
      Some(() => self.sense(3))
    }
    let request_focus = if self.param(13) == 0 {
      None
    } else {
      Some(() => self.sense(4) == 0)
    }
    ignore(
      @speaker.receive(
        host,
        self.param(0),
        auto_discovery?,
        network_generation?,
        request_focus?,
        state_path?=self.option(6),
        client_id=self.option(1).unwrap(),
        token?=self.option(3),
        codec=self.option(4).unwrap_or("auto"),
        listen=self.param(10) != 0,
        discovery_name?=self.option(5),
        bits=self.param(1),
        audio_latency_us=self.param(2),
        max_retries=self.param(3),
        limit=self.param(4),
        device~,
        playout?,
        on_retry=delay => self.retry(delay),
        on_format=fmt => {
          if self.format(fmt.sample_rate, fmt.bit_depth) != 0 {
            fail("output rejected format")
          }
        },
        on_pcm=(_, frame) => {
          if self.data(frame) != 0 {
            fail("output rejected PCM")
          }
        },
      ),
    )
  }
}

///|
#warnings("-alert_internal")
#export_name("moonplay_receiver_main")
pub fn receiver_main(host : Host) -> Int32 {
  try {
    @signal.set_global_cancellation_signals([])
    @runtime_internal.with_event_loop(() => host.listen(), max_worker_count=8)
    0
  } catch {
    err => {
      host.event(@utf8.encode("\{err}\u0000"), true)
      3
    }
  }
}
