///|
async test "bounded library import, duplicate hashes, metadata queries, artwork, analysis and cache reuse" {
  let temp = @fs.tmpdir(prefix="moonplay-library")
  defer @fs.rmdir(temp, recursive=true)
  let dir = temp + "/songs"
  @fs.mkdir(dir + "/record", recursive=true)
  let wave = mic_wav([10000], 48000)
  @fs.write_file(dir + "/record/a.wav", wave)
  @fs.write_file(dir + "/record/b.WAV", wave)
  @fs.write_file(dir + "/record/invalid.wav", b"not an audio file")
  @fs.write_file(temp + "/outside.wav", wave)
  @fs.symlink(target=temp + "/outside.wav", dir + "/alias.wav")
  @fs.symlink(target=temp, dir + "/loop")
  let cover = b"\xff\xd8\xff\xc0\x00\x07\x08\x00\x14\x00\x28"
  @fs.write_file(dir + "/record/cover.jpg", cover)
  let mut port = 0
  let mut probes = 0
  let mut song_id = ""
  @async.with_timeout(12000, () => {
    for pass in 0..<2 {
      run(
        library_root=dir,
        library_index=temp + "/index",
        state_path=temp + "/state",
        probe_file=path => {
          probes += 1
          if path.has_suffix("invalid.wav") {
            return {}
          }
          {
            "title": "Sailing",
            "artist": "M. June",
            "album": "夏天",
            "year": 2026,
          }
        },
        on_ready=addr => port = addr.http.port(),
        await_stop=() => {
          let base = "http://127.0.0.1:\{port}/api/v1"
          let library = base + "/library"
          let group = base + "/groups/default"
          let (_, data) = @http.get(
            library +
            "/tracks?query=sai&artist=m.+june&album=%E5%A4%8F%E5%A4%A9&limit=1",
          )
          let listing = data.json()
          guard listing
            is {
              "tracks": [
                {
                  "id": String(id),
                  "content_hash": String(hash),
                  "artwork_url": String(url),
                  ..
                },
              ],
              "total": 2,
              "skipped": 1,
              ..
            } else {
            fail(listing.stringify())
          }
          assert_false(listing.stringify().contains(temp))
          assert_eq(hash, @hex.encode(Bytes::from_array(@crypto.sha256(wave))))
          let (_, other) = @http.get(library + "/tracks?offset=1")
          assert_true(
            other.json()
            is { "tracks": [{ "duplicate_of": String(first), .. }], .. } &&
            id == first,
          )
          assert_eq(@http.get(library + "/tracks?limit=-1").0.code, 400)
          assert_eq(
            @http.get("http://127.0.0.1:\{port}" + url).1.binary(),
            cover,
          )
          if pass == 0 {
            song_id = id
            assert_eq(probes, 3)
            let spec : Json = { "kind": "library", "uri": Json(id) }
            let body : Json = {
              "playlist": { "tracks": [spec] },
              "dsp": { "loudness_normalization": true },
            }
            assert_eq(
              @http.request(
                group,
                Patch,
                { "Content-Type": "application/json" },
                body.stringify(),
              ).0.code,
              200,
            )
            let (res, _) = @http.post(library + "/loudness/scan", "{}", headers={
              "Content-Type": "application/json",
            })
            assert_eq(res.code, 202)
            while !(@http.get(library + "/loudness/status").1.json()
                  is { "running": false, "scanned": 2, "failed": 0, .. }) {
              @async.sleep(10)
            }
            for path in ["../outside.wav", "alias.wav", temp + "/outside.wav"] {
              let invalid : Json = {
                "source": { "kind": "file", "uri": Json(path) },
              }
              assert_eq(
                @http.request(
                  group,
                  Patch,
                  { "Content-Type": "application/json" },
                  invalid.stringify(),
                ).0.code,
                400,
              )
            }
          } else {
            assert_eq(id, song_id)
            assert_eq(probes, 4)
            assert_true(
              listing
              is {
                "tracks": [
                  {
                    "true_peak_db": Number(_, ..),
                    "integrated_lufs": Number(_, ..),
                    ..
                  },
                ],
                ..
              },
            )
            @fs.remove(dir + "/record/b.WAV")
            let (_, refresh) = @http.post(library + "/refresh", "{}", headers={
              "Content-Type": "application/json",
            })
            assert_true(
              refresh.json() is { "total": 1, "removed": 1, "reused": 1, .. },
            )
          }
          assert_eq(@http.get(group + "/artwork").1.binary(), cover)
          let snap = @http.get(base + "/snapshot").1.json()
          assert_true(
            snap
            is {
              "groups": {
                "default": {
                  "source": { "kind": "library", .. },
                  "current_metadata": {
                    "title": "Sailing",
                    "replay_gain_db": Number(_, ..),
                    ..
                  },
                  ..
                },
                ..
              },
              ..
            },
          )
        },
      )
    }
  })
}

///|
async test "artwork slot selection respects format, dimensions and binary timestamps" {
  let jpeg = b"\xff\xd8\xff\xc0\x00\x07\x08\x00\x14\x00\x28"
  let art = Artwork::parse(jpeg).unwrap()
  assert_eq(
    art.channel([{ "format": "jpeg", "source": "album", "max_bytes": 10 }]),
    None,
  )
  assert_eq(
    art.channel([{ "format": "jpeg", "source": "album", "max_bytes": 11 }]),
    Some(0),
  )
  let p = Player::new({
    id: "panel",
    name: "Panel",
    capacity: 0,
    format: test_pcm(),
  })
  p.roles = ["artwork@v1"]
  p.artwork_channels = [
    { "format": "png", "source": "album" },
    { "format": "jpeg", "source": "album", "width": 30 },
    { "format": "jpeg", "source": "album", "width": 40, "height": 20 },
  ]
  p.send_artwork(Some(art), 1000L)
  guard p.out.try_get() is Some(Text(header)) &&
    header.contains("stream/start") &&
    p.out.try_get() is Some(Binary(bytes)) else {
    fail("expected artwork")
  }
  let frame = @core.Frame::decode(bytes)
  assert_eq(frame.kind, 10)
  assert_eq(frame.timestamp_us, 1000L)
  assert_eq(frame.payload.to_owned(), jpeg)
}
