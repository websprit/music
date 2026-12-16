///|
/// Optional independent check. Exercise prediction, verbatim noise and
/// constant samples in a single live FLAC stream with no total sample count.
#skip("requires ffmpeg on PATH")
async test "FFmpeg decodes each live FLAC stream to the original PCM" {
  for bits in [16, 24] {
    let enc = @flac.Stream::new({
      codec: "pcm",
      sample_rate: 48000,
      bit_depth: bits,
      channels: 2,
    })
    let width = bits / 8
    let bytes = 960 * 2 * width
    let mut seed = 7U
    let noise = Bytes::makei(bytes, _ => {
      seed = seed * 1664525U + 1013904223U
      (seed >> 24).to_byte()
    })
    let signal = Bytes::makei(bytes, i => {
      let frame = i / width / 2
      let sample = if i / width % 2 == 0 {
        (frame * 29 - 12000) << (bits - 16)
      } else {
        1 << (bits - 1)
      }
      (sample >> (i % width * 8)).to_byte()
    })
    let silent = Bytes::make(bytes, 0)
    let wire = enc.header() +
      enc.encode(signal, 0) +
      enc.encode(noise, 1) +
      enc.encode(silent, 2)
    let fmt = "s\{bits}le"
    let result = @shell.Cmd(
      "ffmpeg",
      [
        "-nostdin",
        "-v",
        "error",
        "-xerror",
        "-f",
        "flac",
        "-i",
        "pipe:0",
        "-c:a",
        "pcm_" + fmt,
        "-f",
        fmt,
        "pipe:1",
      ],
      stdin=Binary(wire),
    ).output(timeout_ms=10000)
    result.check()
    assert_true(result.stdout_bytes() == signal + noise + silent)
  }
}
