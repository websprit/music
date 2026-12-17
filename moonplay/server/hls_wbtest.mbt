///|
test "VOD references are limited to the selected origin, clear segments and finite lists" {
  let base = "https://music.example/one/index.m3u8?session=1"
  let text = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:1,\np0.m4s\n#EXTINF:2,\n/p1.m4s?i=1\n#EXT-X-ENDLIST"
  guard vod_playlist(base, text) is Segments(links) else {
    fail("media expected")
  }
  assert_eq(links, [
    "https://music.example/one/init.mp4", "https://music.example/one/p0.m4s", "https://music.example/p1.m4s?i=1",
  ])
  for
    uri in [
      "http://music.example/f", "//else.example/f", "https://else.example/f", "file:///etc/passwd",
      "https://music.example@else.example/f", "///f", "path\\file", "data:audio/ogg,abc",
      "",
    ] {
    assert_true((Some(media_link(base, uri)) catch { _ => None }) is None)
  }
  for
    body in [
      "#EXTINF:1,\n0.ts\n", "#EXTINF:1,\n#EXT-X-ENDLIST", "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:1,\n0.ts\n#EXT-X-ENDLIST",
      "#EXT-X-BYTERANGE:32@0\n#EXTINF:1,\n0.ts\n#EXT-X-ENDLIST", "#EXTINF:1,\n0.ts\n#EXT-X-ENDLIST\n#EXTINF:2,\n1.ts",
      "#EXT-X-STREAM-INF:BANDWIDTH=1\n//else.example/variant",
    ] {
    assert_true(
      (Some(vod_playlist(base, "#EXTM3U\n" + body)) catch { _ => None }) is None,
    )
  }
}

///|
#skip("requires ffmpeg on PATH")
async test "a two-level authenticated HLS source decodes all segments from a local file" {
  let dir = @fs.tmpdir(prefix="moonplay-vod")
  defer @fs.rmdir(dir, recursive=true)
  let http = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  defer http.close()
  let origin = "http://\{http.addr}"
  let mut served = 0
  let media = {
    ..Media::empty(),
    origins: [origin],
    decode: Some((file, wav) => {
      @shell.Cmd("ffmpeg", [
        "-nostdin", "-v", "error", "-protocol_whitelist", "file", "-format_whitelist",
        "mpegts,mov,mp4,m4a,3gp,3g2,mj2,aac", "-i", file, "-vn", "-ac", "2", "-ar",
        "48000", "-c:a", "pcm_s24le", wav,
      ]).run(timeout_ms=10000)
    }),
  }
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true, () => {
      http.run_forever(allow_failure=true) <| ((req, _, conn) => {
        if req.headers.get("authorization") != Some("Bearer test") {
          return conn.send_response(401, "Unauthorized")
        }
        conn.send_response(200, "OK")
        if req.path == "/top" {
          return conn.write(
            b"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=128000\ntracks/song.m3u8\n",
          )
        }
        guard req.path.strip_prefix("/tracks/") is Some(name) &&
          !name.contains("/") &&
          !name.contains("..") else {
          fail("invalid media request")
        }
        served += 1
        conn.write(@fs.read_file(dir + "/" + name.to_owned()).binary())
      })
    })
    for kind in ["mpegts", "fmp4"] {
      @shell.Cmd("ffmpeg", [
        "-nostdin",
        "-v",
        "error",
        "-y",
        "-f",
        "lavfi",
        "-i",
        "sine=frequency=523:duration=2.3",
        "-c:a",
        "aac",
        "-f",
        "hls",
        "-hls_time",
        "1",
        "-hls_playlist_type",
        "vod",
        "-hls_segment_type",
        kind,
        dir + "/song.m3u8",
      ]).run(timeout_ms=10000)
      let before = served
      let track = media.load_file(origin + "/top", headers={
        "Authorization": "Bearer test",
      })
      defer track.dispose()
      assert_true(served >= before + 4)
      let source = track.source.unwrap()
      assert_true(source.frames > 105600L && source.frames < 120000L)
      let read = (source.reader)()
      for start in [4800L, 52800L, 100800L] {
        assert_true(read(start).iter().any(s => s.abs() > 10000))
      }
    }
  }
}
