///|
async fn main {
  let args = @env.args()
  if args.length() > 4 || args.get(1) == Some("--help") {
    println(
      "moon run server/cmd -- [websocket-port=8927] [udp-port=8928] [input.wav|input.flac]",
    )
    return
  }
  let port = @string.parse_int(args.get(1).unwrap_or("8927"))
  let udp_port = @string.parse_int(args.get(2).unwrap_or("8928"))
  let label = @env.get_env_var("MOONPLAY_MDNS_NAME")
  @server.run(
    bind_ip=@env.get_env_var("MOONPLAY_BIND_IP").unwrap_or("127.0.0.1"),
    port~,
    udp_port~,
    server_id=@env.get_env_var("MOONPLAY_SERVER_ID").unwrap_or("moonplay-local"),
    name=@env.get_env_var("MOONPLAY_NAME").unwrap_or(
      label.unwrap_or("moonplay"),
    ),
    source_path?=args.get(3),
    state_path?=@env.get_env_var("MOONPLAY_STATE_FILE"),
    discovery_name?=label,
    control_token?=@env.get_env_var("MOONPLAY_CONTROL_TOKEN"),
    device_token?=@env.get_env_var("MOONPLAY_DEVICE_TOKEN"),
    on_ready=addr => {
      println("moonplay ws://\{addr.http}\{@core.WS_PATH}  UDP \{addr.udp}")
    },
  )
}
