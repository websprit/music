///|
async fn main {
  let args = @env.args()
  if args.get(1) == Some("--devices") {
    println(Json::array(@portaudio.devices()).stringify())
    return
  }
  if args.get(1)
    is Some(
      "--discover"
      | "--discover-speakers"
      | "--watch"
      | "--watch-speakers",
    ) {
    guard args.length() == 3 else {
      fail("choose a discovery command and one local IPv4 interface")
    }
    let speaker = args[1].has_suffix("-speakers")
    if args[1].has_prefix("--watch") {
      @discovery.watch(() => args[2], speaker~, on_change=services => {
        println(Json(services).stringify())
        true
      })
    } else {
      let services = @discovery.browse(args[2], speaker~)
      println(Json(services).stringify())
    }
    return
  }
  if args.length() > 7 || args.get(1) == Some("--help") {
    println(
      "moon run speaker/cmd -- [host=127.0.0.1] [port=8927] [chunks=100] [new-file.wav|new-file.pcm|play|alsa:device|portaudio|portaudio:index|-] [0|16|24|mono16|mono24|flac|flac16|flac24|opus|auto] [client-id]",
    )
    println("moon run speaker/cmd -- --devices")
    println(
      "moon run speaker/cmd -- [--discover|--watch|--discover-speakers|--watch-speakers] LOCAL_IPV4",
    )
    return
  }
  let host = args.get(1).unwrap_or("127.0.0.1")
  let port = @string.parse_int(args.get(2).unwrap_or("8927"))
  let limit = @string.parse_int(args.get(3).unwrap_or("100"))
  let (codec, bits) = match args.get(5).unwrap_or("0") {
    "mono16" => ("pcm", 16)
    "mono24" => ("pcm", 24)
    "opus" => ("opus", 16)
    "auto" => ("auto", 16)
    "flac" => ("flac", 0)
    "flac16" => ("flac", 16)
    "flac24" => ("flac", 24)
    raw => ("pcm", @string.parse_int(raw))
  }
  let path = args.get(4).unwrap_or("-")
  let desktop = path == "portaudio" || path.has_prefix("portaudio:")
  let hardware = desktop || path.has_prefix("alsa:")
  let wav = path.to_lower().has_suffix(".wav")
  guard limit >= 0 &&
    bits is (0 | 16 | 24) &&
    (port > 0 || (host == "auto" && port == 0)) &&
    port <= 65535 else {
    fail("check port, chunk count and bit depth")
  }
  let latency_us = @string.parse_int(
    @env.get_env_var("MOONPLAY_AUDIO_LATENCY_US").unwrap_or("0"),
  )
  let retries = @string.parse_int(
    @env.get_env_var("MOONPLAY_RETRIES").unwrap_or(
      if limit == 0 {
        "-1"
      } else {
        "0"
      },
    ),
  )
  let client_id = args.get(6).unwrap_or("moonplay-speaker")
  let continuous = match @env.get_env_var("MOONPLAY_CONTINUOUS") {
    None => limit == 0
    Some("0") => false
    Some("1") => true
    _ => fail("MOONPLAY_CONTINUOUS must be 0 or 1")
  }
  let auto_discovery : @speaker.AutoDiscovery? = if host == "auto" {
    guard @env.get_env_var("MOONPLAY_INTERFACE_IP") is Some(ip) else {
      fail("set MOONPLAY_INTERFACE_IP to a local IPv4 address for discovery")
    }
    Some({
      interface_ip: () => ip,
      server_id: @env.get_env_var("MOONPLAY_TARGET_ID"),
      name_filter: @env.get_env_var("MOONPLAY_TARGET_NAME"),
      accept: if @env.get_env_var("MOONPLAY_APPROVED_SENDER") is Some(target) {
        Some(ep => "\{ep.host}:\{ep.port}" == target)
      } else {
        None
      },
    })
  } else {
    None
  }
  let report = @async.with_task_group() <| group => {
    let mut sink : @alsa.Sink? = None
    defer (if sink is Some(s) { s.close() })
    let mut pa : @portaudio.Sink? = None
    defer (if pa is Some(s) { s.close() })
    let playout : @speaker.Playout? = if desktop {
      Some({
        lead_us: 60000L,
        queued_frames: () => {
          if pa is Some(s) {
            s.queued_frames()
          } else {
            None
          }
        },
        flush: () => if pa is Some(s) { s.clear() },
      })
    } else if path.has_prefix("alsa:") {
      Some({
        lead_us: 25000L,
        queued_frames: () => {
          if sink is Some(s) {
            s.queued_frames()
          } else {
            None
          }
        },
        flush: () => if sink is Some(s) { s.clear() },
      })
    } else {
      None
    }
    let mut process : @process.Process? = None
    let mut stream : @process.WriteToProcess? = None
    defer (if stream is Some(s) { s.close() })
    let mut file : @fs.File? = None
    defer (if file is Some(f) { f.close() })
    let mut output : @core.AudioFormat? = None
    let mut bytes = 0L
    let report = @speaker.receive(
      host,
      port,
      auto_discovery?,
      state_path?=@env.get_env_var("MOONPLAY_SPEAKER_STATE_FILE"),
      client_id~,
      listen=@env.get_env_var("MOONPLAY_LISTEN") == Some("1"),
      discovery_name?=@env.get_env_var("MOONPLAY_SPEAKER_MDNS_NAME"),
      on_listening=addr => {
        println("moonplay speaker ws://\{addr}\{@core.WS_PATH}")
      },
      ws_path=@env.get_env_var("MOONPLAY_WS_PATH").unwrap_or(@core.WS_PATH),
      audio_latency_us=latency_us,
      limit~,
      continuous~,
      max_retries=retries,
      keep_late=path != "-" && path != "play" && !hardware,
      on_retry=ms => println("connection lost, retry in \{ms} ms"),
      bits~,
      mono=args.get(5) is Some("mono16" | "mono24"),
      codec~,
      playout?,
      token?=@env.get_env_var("MOONPLAY_DEVICE_TOKEN"),
      on_format=format => {
        if (hardware || path == "-" || path == "play") && output != Some(format) {
          // ffplay reads raw PCM at one rate. Discard the old process and
          // its buffered samples before handing it another format.
          if stream is Some(writer) && process is Some(old) {
            writer.close()
            stream = None
            process = None
            old.cancel()
          }
          if sink is Some(s) {
            s.close()
          }
          if pa is Some(s) {
            s.close()
          }
          pa = None
          sink = None
          output = None
        }
        if output is None {
          output = Some(format)
          println(
            "PCM \{format.sample_rate} Hz, stereo, \{format.bit_depth}-bit LE",
          )
          if desktop {
            let index = if path == "portaudio" {
              -1
            } else {
              @string.parse_int(path[10:])
            }
            pa = Some(@portaudio.Sink::open(format, index~))
          } else if path.strip_prefix("alsa:") is Some(device) {
            let s32 = @env.get_env_var("MOONPLAY_ALSA_S32") == Some("1")
            sink = Some(@alsa.Sink::open(device.to_owned(), format, s32~))
            if s32 {
              println("alsa_format=S32_LE")
            }
          } else if path == "play" {
            let (input, writer) = @process.write_to_process()
            stream = Some(writer)
            let codec = if format.bit_depth == 24 { "s24le" } else { "s16le" }
            process = Some(
              @process.spawn(
                group,
                "ffplay",
                [
                  "-nodisp",
                  "-autoexit",
                  "-loglevel",
                  "error",
                  "-f",
                  codec,
                  "-sample_rate",
                  format.sample_rate.to_string(),
                  "-ch_layout",
                  "stereo",
                  "-i",
                  "pipe:0",
                ],
                stdin=input,
              ),
            )
          } else if path != "-" {
            let f = @fs.create(path, allow_existing=false)
            file = Some(f)
            if wav {
              f.write(format.wav_header(0L))
            }
          }
        }
        guard output == Some(format) else {
          fail("cannot put two PCM formats into the same capture file")
        }
      },
      on_pcm=(format, frame) => {
        if pa is Some(s) {
          s.write(frame.payload)
        }
        if sink is Some(s) {
          s.write(frame.payload)
        }
        if stream is Some(s) {
          s.write(frame.payload)
        }
        if file is Some(f) {
          let next = bytes + frame.payload.length().to_int64()
          if wav && next > 4294967258L {
            fail("WAV size limit reached")
          }
          f.write(frame.payload)
          bytes = next
          if wav {
            f.write_at(format.wav_header(bytes), position=0L)
          }
        }
      },
    )
    if sink is Some(s) {
      s.drain()
      match s.observation() {
        Timestamped(age_us~) => println("clock=alsa_monotonic age_us=\{age_us}")
        Estimated => println("clock=estimated")
        Unavailable => println("clock=unavailable")
      }
      println(
        "correction_ppm=\{report.correction_ppm} hard_adjustments=\{report.hard_adjustments} recoveries=\{s.recoveries()}",
      )
    }
    if pa is Some(s) {
      s.drain()
      println(
        "correction_ppm=\{report.correction_ppm} hard_adjustments=\{report.hard_adjustments} underruns=\{s.underruns()}",
      )
    }
    if stream is Some(s) && process is Some(p) {
      s.close()
      stream = None
      let status = @async.with_timeout(10000, () => p.wait())
      guard status == 0 else { fail("ffplay exit code \{status}") }
    }
    report
  }
  println(
    "chunks=\{report.chunks} frames=\{report.frames} bytes=\{report.bytes} dropped=\{report.dropped} retries=\{report.retries}",
  )
  println(
    "late=\{report.late} late_kept=\{report.late_kept} max_late_us=\{report.max_late_us} out_of_order=\{report.out_of_order} queue_overruns=\{report.queue_overruns} no_clock=\{report.no_clock} playout_cuts=\{report.playout_cuts}",
  )
  println(
    "first_pts_us=\{report.first_pts_us} last_pts_us=\{report.last_pts_us} udp_samples=\{report.udp_samples} ws_samples=\{report.ws_samples}",
  )
}
