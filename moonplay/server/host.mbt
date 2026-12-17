///|
/// Effective socket addresses, including ports selected by the system.
pub struct Listening {
  http : @socket.Addr
  udp : @socket.Addr
}

///|
/// Run the sender in the caller's task tree. No environment variables, files,
/// process exits or detached workers are required. A port of zero requests an
/// available port. The caller can cancel this task or return from await_stop.
/// All sessions and both listeners close before this function returns.
pub async fn run(
  bind_ip~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  udp_port~ : Int32 = 0,
  server_id~ : String = "moonplay-local",
  identity_path? : String,
  name~ : String = "moonplay",
  source_path? : String,
  pcm? : PcmSource,
  test_tone~ : Bool = false,
  library_root? : String,
  library_index? : String,
  probe_file? : async (String) -> Json,
  read_artwork? : async (String) -> Bytes,
  control? : LocalControl,
  outbound~ : Array[SpeakerTarget] = [],
  network_origins~ : Array[String] = [],
  decode_file? : async (String, String) -> Unit,
  clips~ : Map[String, PcmSource] = Map([]),
  state_path? : String,
  discovery_name? : String,
  control_token? : String,
  require_trusted_device~ : Bool = false,
  device_token? : String,
  on_ready~ : (Listening) -> Unit raise = _ => (),
  await_stop? : async () -> Unit,
) -> Unit {
  guard port >= 0 && port <= 65535 && udp_port >= 0 && udp_port <= 65535 else {
    fail("port must be in 0..65535")
  }
  let host = if bind_ip.contains(":") && !bind_ip.has_prefix("[") {
    "[" + bind_ip + "]"
  } else {
    bind_ip
  }
  let http_addr = @socket.Addr::parse("\{host}:\{port}")
  let udp_addr = @socket.Addr::parse("\{host}:\{udp_port}")
  // Reject invalid remote access configuration before opening a listener.
  ignore(Access::new(http_addr, udp_addr, control_token, device_token))
  // The app can close a live session and immediately restart on a fixed
  // port. Allow TIME_WAIT sockets, with no load balancing between listeners.
  let http = @socket.TcpServer(http_addr, reuse_addr=true)
  defer http.close()
  let udp = @socket.UdpServer(udp_addr)
  defer udp.close()
  run_listener(
    Tcp(http),
    udp,
    server_id~,
    identity_path?,
    name~,
    source_path?,
    pcm?,
    test_tone~,
    library_root?,
    library_index?,
    probe_file?,
    read_artwork?,
    control?,
    outbound~,
    network_origins~,
    decode_file?,
    clips~,
    state_path?,
    discovery_name?,
    control_token?,
    require_trusted_device~,
    device_token?,
    on_ready~,
    await_stop?,
  )
}
