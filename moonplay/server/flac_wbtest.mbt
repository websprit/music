///|
/// A 32-sample recording with the last metadata flag and total samples
/// patched into our own streaming encoder's header. No seek table.
fn short_flac() -> Bytes raise {
  let stream = @flac.Stream::new({
    codec: "pcm",
    sample_rate: 48000,
    bit_depth: 16,
    channels: 2,
  })
  let header = stream.header()
  let first = Bytes::makei(128, i => (i * 59).to_byte())
  header[:25].to_owned() +
  b"\x20" +
  header[26:].to_owned() +
  stream.encode(first, 0)
}

///|
async test "native FLAC shorter than one tick loops across sample boundaries without a filename extension" {
  let dir = @fs.tmpdir(prefix="moonplay-tiny")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/audio"
  @fs.write_file(path, short_flac())
  let f = Source::open(path)
  defer f.close()
  assert_eq(f.rate, 48000)
  assert_eq(f.frames, 32L)
  let read = (f.reader)()
  for position in [0L, 1L, 31L, 32L, 103L] {
    let data = encode_pcm(read(position), 16)
    let expected = Bytes::makei(3840, i => {
      ((position.to_int() * 4 + i) % 128 * 59).to_byte()
    })
    assert_true(data == expected)
  }
}

///|
async test "reject unknown sample count, inconsistent metadata lengths, corrupt frames and truncated files" {
  let dir = @fs.tmpdir(prefix="moonplay-bad-flac")
  defer @fs.rmdir(dir, recursive=true)
  let data = short_flac()
  for
    i, raw in [
      data[:25].to_owned() + b"\x00" + data[26:].to_owned(),
      data[:4].to_owned() +
      b"\x00" +
      data[5:42].to_owned() +
      b"\x86\xff\xff\xff",
      data[:data.length() - 2].to_owned() + b"\xff\xff",
      data[:data.length() - 1].to_owned(),
      data[:42].to_owned(),
      b"fLaC",
    ] {
    let path = dir + "/bad\{i}.flac"
    @fs.write_file(path, raw)
    let src = Some(Source::open(path)) catch { _ => None }
    if src is Some(file) {
      file.close()
      fail("bad FLAC was accepted \{i}")
    }
  }
}

///|
#skip("requires ffmpeg on PATH")
async test "FFmpeg FLAC mono and all stereo decorrelations decode bit exactly across linear playback, seeks and wrap" {
  let dir = @fs.tmpdir(prefix="moonplay-native-flac")
  defer @fs.rmdir(dir, recursive=true)
  for i, mode in ["mono", "indep", "left_side", "right_side", "mid_side"] {
    let channels = if mode == "mono" { 1 } else { 2 }
    for bits in [16, 24] {
      let path = dir + "/\{mode}-\{bits}.flac"
      let width = bits / 8
      let rate = [44100, 48000, 88200, 96000, 192000][i]
      let count = 25057
      let samples = Array::makei(count * channels, j => {
        let n = j / channels
        let signal = @math.sin(n.to_double() * 0.035) * 0.71 +
          @math.sin(n.to_double() * 0.119) * 0.18
        let delta = if j % channels == 0 { 0 } else { n % 89 - 44 }
        (signal * (1 << (bits - 1)).to_double()).to_int() + delta
      })
      let raw = Bytes::makei(samples.length() * width, k => {
        (samples[k / width] >> (8 * (k % width))).to_byte()
      })
      let args = [
        "-nostdin",
        "-v",
        "error",
        "-xerror",
        "-f",
        "s\{bits}le",
        "-ar",
        rate.to_string(),
        "-ac",
        channels.to_string(),
        "-i",
        "pipe:0",
        "-c:a",
        "flac",
        "-frame_size",
        "1024",
        "-lpc_type",
        if bits == 16 {
          "levinson"
        } else {
          "cholesky"
        },
        "-min_partition_order",
        "2",
        "-max_partition_order",
        "6",
      ]
      if channels == 2 {
        args.append(["-ch_mode", mode])
      }
      args.push(path)
      let converted = @shell.Cmd("ffmpeg", args, stdin=Binary(raw)).output(
        timeout_ms=10000,
      )
      guard converted.exit_code() == 0 else {
        fail("\{mode} \{bits} \{converted.stderr()}")
      }
      let src = Source::open(path)
      defer src.close()
      assert_eq(src.frames, count.to_int64())
      assert_eq(src.rate, rate)
      let positions = [
        0,
        rate / 50,
        23202,
        1919,
        15033,
        count - 1,
        0,
        count + 20,
      ]
      for n in 0..<(count / (rate / 50) + 1) {
        positions.push(n * (rate / 50))
      }
      let read = (src.reader)()
      for pos in positions {
        let pcm = read(pos.to_int64())
        assert_eq(pcm.length(), 2 * (rate / 50))
        for k, actual in pcm {
          let index = (pos + k / 2) % count * channels + k % channels
          if actual != samples[index] << (24 - bits) {
            fail(
              "\{mode} \{bits}-bit FLAC mismatch after seeking to \{pos} at sample \{k}",
            )
          }
        }
      }
    }
  }
}
