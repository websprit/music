///|
async fn main {
  let args = @env.args()
  if args.length() > 5 || args.length() == 4 || args.get(1) == Some("--help") {
    println(
      "moon run speaker/relay/cmd -- [port=8927] [udp-port=8928] [left-id right-id] < stereo48.s16le",
    )
    return
  }
  let pair = if args.length() == 5 { Some((args[3], args[4])) } else { None }
  let input : &@io.Reader = @stdio.stdin
  let mut tail = b""
  let result = @relay.run(
    () => {
      while input.read_some(max_len=3840 - tail.length()) is Some(b) {
        tail = tail + b
        if tail.length() == 3840 {
          let next = tail
          tail = b""
          return Some(next)
        }
      }
      if tail.is_empty() {
        return None
      }
      guard tail.length() % 4 == 0 else { fail("incomplete final PCM frame") }
      let last = tail
      tail = b""
      Some(last)
    },
    port=@string.parse_int(args.get(1).unwrap_or("8927")),
    udp_port=@string.parse_int(args.get(2).unwrap_or("8928")),
    bind_ip=@env.get_env_var("MOONPLAY_BIND_IP").unwrap_or("127.0.0.1"),
    server_id=@env.get_env_var("MOONPLAY_SERVER_ID").unwrap_or("moonplay-relay"),
    control_token?=@env.get_env_var("MOONPLAY_CONTROL_TOKEN"),
    device_token?=@env.get_env_var("MOONPLAY_DEVICE_TOKEN"),
    discovery_name?=@env.get_env_var("MOONPLAY_MDNS_NAME"),
    pair?,
    on_ready=address => {
      @stdio.stdout.write(
        "moonplay relay http://\{address.http}/ui udp=\{address.udp}\n",
      )
    },
  )
  @stdio.stdout.write(result.stringify() + "\n")
}
