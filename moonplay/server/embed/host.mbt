///|
/// Opaque pointer to a borrowed moonplay_server_options. The C wrapper
/// serializes calls and keeps it alive for the entire event loop.
#external
pub type Host

///|
extern "c" fn Host::text(self : Host, field : Int32) -> Bytes = "moonplay_host_text"

///|
extern "c" fn Host::ready(self : Host, port : Int32, udp : Int32) -> Unit = "moonplay_host_ready"

///|
extern "c" fn Host::should_stop(self : Host) -> Bool = "moonplay_host_stop"

///|
#borrow(dst)
extern "c" fn Host::read(
  self : Host,
  first : Int64,
  count : Int32,
  dst : FixedArray[Byte],
) -> Int32 = "moonplay_host_read"

///|
#borrow(msg)
extern "c" fn Host::error(self : Host, msg : Bytes) -> Unit = "moonplay_host_error"

///|
fn Host::option(self : Host, field : Int32) -> String? raise {
  let bytes = self.text(field)
  let n = bytes.length()
  guard n > 0 else { return None }
  guard bytes[n - 1] == 0 else { fail("host string exceeds 4096 bytes") }
  Some(@utf8.decode(bytes[:n - 1], ignore_bom=false))
}

///|
/// The CLI event-loop entry point exits the process on an uncaught error.
/// Catch errors at this boundary and return them to the calling application.
#warnings("-alert_internal")
#export_name("moonplay_sender_main")
pub fn sender_main(
  host : Host,
  port : Int32,
  udp_port : Int32,
  sample_rate : Int32,
  channels : Int32,
  bit_depth : Int32,
  frames : Int64,
) -> Int32 {
  try {
    let pcm : @server.PcmSource? = match host.option(8) {
      Some(id) =>
        Some({
          id,
          sample_rate,
          channels,
          bit_depth,
          frames,
          read_at: (first, count) => {
            let size = channels * (bit_depth / 8) * count
            let dst = FixedArray::make(size, b'\x00')
            guard host.read(first, count, dst) == size else {
              fail("host PCM read failed")
            }
            Bytes::from_array(dst)
          },
        })
      None => None
    }
    @signal.set_global_cancellation_signals([])
    @runtime_internal.with_event_loop(
      () => {
        @server.run(
          bind_ip=host.option(0).unwrap_or("127.0.0.1"),
          server_id=host.option(1).unwrap_or("moonplay-local"),
          name=host.option(2).unwrap_or("moonplay"),
          port~,
          udp_port~,
          pcm?,
          source_path?=host.option(3),
          state_path?=host.option(4),
          discovery_name?=host.option(5),
          control_token?=host.option(6),
          device_token?=host.option(7),
          on_ready=addr => host.ready(addr.http.port(), addr.udp.port()),
          await_stop=() => {
            while !host.should_stop() {
              @async.sleep(20)
            }
          },
        )
      },
      max_worker_count=16,
    )
    0
  } catch {
    err => {
      host.error(@utf8.encode("\{err}\u0000"))
      3
    }
  }
}
