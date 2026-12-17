///|
async fn Wav::open(path : String) -> Wav {
  let file = @fs.open(path, mode=ReadOnly)
  errdefer file.close()
  Wav::read_header(file)
}

///|
async test "3-frame mono WAV with odd sized metadata loops from any sample" {
  let dir = @fs.tmpdir(prefix="moonplay-mono")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/odd.wav"
  let format : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 1,
    bit_depth: 16,
  }
  let header = format.wav_header(6L)
  let content = b"RIFF\x36\x00\x00\x00WAVEJUNK\x03\x00\x00\x00xyz\x00" +
    header[12:].to_owned() +
    b"\x00\x80\x01\x00\xff\x7f"
  @fs.write_file(path, content)
  let wav = Wav::open(path)
  defer wav.file.close()
  assert_eq(wav.start, 56L)
  assert_eq(wav.frames, 3L)
  let out = wav.chunk(4L)
  assert_eq(out.length(), 1920)
  assert_eq(out[:6].to_owned(), [256, 256, 8388352, 8388352, -8388608, -8388608])
  assert_eq(out[1914:].to_owned(), out[:6].to_owned())
}

///|
async test "32-bit stereo WAV truncates low bytes and wraps across a read boundary" {
  let dir = @fs.tmpdir(prefix="moonplay-32")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/32.wav"
  let format : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 44100,
    channels: 2,
    bit_depth: 32,
  }
  let raw = b"\xff\x00\x00\x80\x11\xff\xff\x7f" + Bytes::make(882 * 8, 0)
  @fs.write_file(path, format.wav_header(raw.length().to_int64()) + raw)
  let wav = Wav::open(path)
  defer wav.file.close()
  let out = wav.chunk(882L)
  assert_eq(out.length(), 1764)
  assert_eq(out[:6].to_owned(), [0, 0, -8388608, 8388607, 0, 0])
}

///|
async test "extensible 24-bit integer WAV skips padding and preserves the signed value" {
  let dir = @fs.tmpdir(prefix="moonplay-24")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/24.wav"
  let raw = b"RIFF\x40\x00\x00\x00WAVEfmt \x28\x00\x00\x00" +
    b"\xfe\xff\x01\x00\x80\xbb\x00\x00\x80\x32\x02\x00\x03\x00\x18\x00" +
    b"\x16\x00\x18\x00\x04\x00\x00\x00" +
    b"\x01\x00\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x71" +
    b"data\x03\x00\x00\x00\x00\x00\x80\x00"
  @fs.write_file(path, raw)
  let wav = Wav::open(path)
  defer wav.file.close()
  let out = wav.chunk(0L)
  assert_eq(out.length(), 1920)
  assert_true(out.iter().all(x => x == -8388608))
}

///|
async test "malformed WAV input fails before broadcasting partial frames" {
  let dir = @fs.tmpdir(prefix="moonplay-invalid")
  defer @fs.rmdir(dir, recursive=true)
  let format : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 48000,
    channels: 2,
    bit_depth: 16,
  }
  let src = format.wav_header(4L) + b"\x00\xff\x11\x22"
  for
    i, raw in [
      src[:9].to_owned(),
      src[:46].to_owned(),
      format.wav_header(0L),
      src[:20].to_owned() + b"\x03" + src[21:].to_owned(),
      src[:32].to_owned() + b"\x06" + src[33:].to_owned(),
      src[:40].to_owned() + b"\x03" + src[41:].to_owned(),
      src[:40].to_owned() + b"\xff\xff\xff\xff" + src[44:].to_owned(),
      b"RIFF\x10\x00\x00\x00WAVEdata\x04\x00\x00\x00test",
    ] {
    let path = dir + "/invalid-\{i}.wav"
    @fs.write_file(path, raw)
    let result = Some(Wav::open(path)) catch { _ => None }
    if result is Some(w) {
      w.file.close()
      fail("accepted malformed case \{i}")
    }
  }
}

///|
async test "native Float32 WAV at 32 kHz clamps extreme values and silences NaN" {
  let dir = @fs.tmpdir(prefix="moonplay-float")
  defer @fs.rmdir(dir, recursive=true)
  let path = dir + "/samples.wav"
  let format : @core.AudioFormat = {
    codec: "pcm",
    sample_rate: 32000,
    channels: 2,
    bit_depth: 32,
  }
  let data = b"\x00\x00\x80\xbf\x00\x00\x80\x3f\x00\x00\xc0\x7f\x00\x00\x00\x3f"
  let hdr = format.wav_header(16L)
  @fs.write_file(
    path,
    hdr[:20].to_owned() + b"\x03" + hdr[21:].to_owned() + data,
  )
  let file = Wav::open(path)
  defer file.file.close()
  let result = file.chunk(0L)
  assert_eq(result.length(), 1280)
  assert_eq(result[:4].to_owned(), [-8388608, 8388607, 0, 4194304])
}
