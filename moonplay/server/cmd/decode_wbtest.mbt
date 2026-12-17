///|
#skip("requires ffmpeg on PATH")
async test "reject a successfully truncated transcode instead of claiming a short duration" {
  let dir = @fs.tmpdir(prefix="moonplay-convert")
  defer @fs.rmdir(dir, recursive=true)
  let input = dir + "/tone.aiff"
  @shell.Cmd("ffmpeg", [
    "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1",
    input,
  ]).run(timeout_ms=10000)
  let full = dir + "/full.wav"
  decode_to_wav(input, full)
  let size = @fs.file_size(full)
  assert_true(size >= 288000L)
  let short = dir + "/short.wav"
  let accepted = try {
    decode_to_wav(input, short, limit=16384L)
    true
  } catch {
    _ => false
  }
  assert_false(accepted)
  let partial = @fs.file_size(short)
  assert_true(partial >= 16384L && partial < size)
}
