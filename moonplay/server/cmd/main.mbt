///|
async fn main {
  let args = @env.args()
  if args.length() > 4 || args.get(1) == Some("--help") {
    println(
      "moon run server/cmd -- [websocket-port=8927] [udp-port=8928] [file|http(s) URL]",
    )
    return
  }
  let port = @string.parse_int(args.get(1).unwrap_or("8927"))
  let udp_port = @string.parse_int(args.get(2).unwrap_or("8928"))
  let label = @env.get_env_var("MOONPLAY_MDNS_NAME")
  let bind_ip = @env.get_env_var("MOONPLAY_BIND_IP").unwrap_or("127.0.0.1")
  let root = match @env.get_env_var("MOONPLAY_LIBRARY_ROOT") {
    Some(path) => Some(path)
    None =>
      if bind_ip is ("127.0.0.1" | "::1" | "[::1]") &&
        args.get(3) is Some(p) &&
        !p.contains("://") {
        Some(@path.Path(p).dirname().to_string())
      } else {
        None
      }
  }
  let origins = @env.get_env_var("MOONPLAY_NETWORK_ORIGINS")
    .unwrap_or("")
    .split(",")
    .filter(x => !x.trim().is_empty())
    .map(x => x.trim().to_owned())
    .to_array()
  let outbound : Array[@server.SpeakerTarget] = []
  if @env.get_env_var("MOONPLAY_SPEAKER_HOST") is Some(host) {
    let port = @string.parse_int(
      @env.get_env_var("MOONPLAY_SPEAKER_PORT").unwrap_or("8929"),
    )
    let client_id = @env.get_env_var("MOONPLAY_SPEAKER_ID").unwrap_or(
      "moonplay-speaker",
    )
    outbound.push({
      host,
      port,
      client_id,
      token: @env.get_env_var("MOONPLAY_SPEAKER_TOKEN"),
    })
  }
  @async.with_task_group() <| group => {
    @server.run(
      require_trusted_device=@env.get_env_var("MOONPLAY_REQUIRE_TRUSTED_DEVICE") ==
        Some("1"),
      outbound~,
      bind_ip~,
      port~,
      udp_port~,
      server_id=@env.get_env_var("MOONPLAY_SERVER_ID").unwrap_or(
        "moonplay-local",
      ),
      identity_path?=@env.get_env_var("MOONPLAY_IDENTITY_FILE"),
      name=@env.get_env_var("MOONPLAY_NAME").unwrap_or(
        label.unwrap_or("moonplay"),
      ),
      source_path?=args.get(3),
      library_root?=root,
      library_index?=@env.get_env_var("MOONPLAY_LIBRARY_INDEX"),
      probe_file=probe,
      read_artwork=file => {
        let output = @shell.Cmd(
          "ffmpeg",
          [
            "-nostdin",
            "-v",
            "error",
            "-protocol_whitelist",
            "file",
            "-format_whitelist",
            FORMATS,
            "-i",
            file,
            "-map",
            "0:v:0",
            "-frames:v",
            "1",
            "-vf",
            "scale=w=min(960\\,iw):h=min(960\\,ih):force_original_aspect_ratio=decrease",
            "-c:v",
            "mjpeg",
            "-f",
            "image2pipe",
            "-",
          ],
          stderr=Discard,
        ).output(timeout_ms=8000, max_output_bytes=4194304)
        output.check()
        output.stdout_bytes()
      },
      network_origins=origins,
      decode_file=(file, wav) => decode_to_wav(file, wav),
      test_tone=@env.get_env_var("MOONPLAY_TEST_TONE") != Some("0"),
      state_path?=@env.get_env_var("MOONPLAY_STATE_FILE"),
      discovery_name?=label,
      control_token?=@env.get_env_var("MOONPLAY_CONTROL_TOKEN"),
      device_token?=@env.get_env_var("MOONPLAY_DEVICE_TOKEN"),
      on_ready=addr => {
        // A parent process starting us on port 0 may be waiting on a pipe.
        group.spawn_bg(allow_failure=true, () => {
          @stdio.stdout.write(
            "moonplay ws://\{addr.http}\{@core.WS_PATH}  UDP \{addr.udp}\n",
          )
        })
      },
    )
  }
}

///|
const FORMATS = "mp3,mov,mp4,m4a,3gp,3g2,mj2,aac,ogg,aiff,wav,flac,ape,dsf,iff,asf,matroska,webm,mpegts"

///|
/// FFmpeg can exit successfully when -fs terminates the transcode early.
/// Check the actual file before the caller can start or cache a partial track.
async fn decode_to_wav(
  file : String,
  wav : String,
  limit~ : Int64 = 1073741824L,
) -> Unit {
  @shell.Cmd(
    "ffmpeg",
    [
      "-nostdin",
      "-v",
      "error",
      "-n",
      "-xerror",
      "-protocol_whitelist",
      "file",
      "-format_whitelist",
      FORMATS,
      "-i",
      file,
      "-vn",
      "-map",
      "0:a:0",
      "-map_metadata",
      "-1",
      "-ac",
      "2",
      "-ar",
      "48000",
      "-c:a",
      "pcm_s24le",
      "-fs",
      limit.to_string(),
      wav,
    ],
    stderr=Discard,
  ).run(timeout_ms=120000)
  guard @fs.file_size(wav) < limit else {
    fail("decoded WAV reached the output limit")
  }
}

///|
async fn probe(file : String) -> Json {
  let result = @shell.Cmd(
    "ffprobe",
    [
      "-v",
      "error",
      "-protocol_whitelist",
      "file",
      "-format_whitelist",
      FORMATS,
      "-show_entries",
      "format=duration:format_tags=title,artist,album,date,track,replaygain_track_gain:stream_disposition=attached_pic",
      "-of",
      "json",
      "-i",
      file,
    ],
    stderr=Discard,
  ).output(timeout_ms=8000, max_output_bytes=65536)
  result.check()
  let raw = @json.parse(result.stdout())
  let tags : Map[String, Json] = Map([])
  if raw is { "format": { "tags": Object(fields), .. }, .. } {
    for k, v in fields {
      let key = k.to_lower()
      match (key, v) {
        ("replaygain_track_gain", String(value)) => {
          let gain = @string.parse_double(
            value.to_lower().trim_end(chars=" db"),
          ) catch {
            _ => continue
          }
          if gain >= -60.0 && gain <= 30.0 {
            tags["replay_gain_db"] = Json(gain)
          }
        }
        ("date" | "track", String(value)) => {
          let n = @string.parse_int(
            value.split(if key == "date" { "-" } else { "/" }).to_array()[0],
          ) catch {
            _ => continue
          }
          tags[if key == "date" { "year" } else { "track_number" }] = Json(n)
        }
        _ => tags[key] = v
      }
    }
  }
  if raw is { "format": { "duration": String(duration), .. }, .. } {
    let secs = @string.parse_double(duration) catch { _ => 0.0 }
    if secs > 0.0 && secs <= 2147483.0 {
      tags["duration_ms"] = Json((secs * 1000.0).round().to_int())
    }
  }
  if raw is { "streams": Array(streams), .. } &&
    streams.any(s => s is { "disposition": { "attached_pic": 1, .. }, .. }) {
    tags["embedded_artwork"] = true
  }
  Json::object(tags)
}
