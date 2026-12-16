///|
/// A finite, seekable clip owned by the host application. Provide interleaved
/// signed little-endian PCM. Different rooms can read independent positions
/// concurrently. A read must return exactly count * channels * depth / 8 bytes.
/// The id identifies this content across restarts when persistence is enabled.
pub(all) struct PcmSource {
  id : String
  sample_rate : Int32
  channels : Int32
  bit_depth : Int32
  frames : Int64
  read_at : async (Int64, Int32) -> Bytes
}

///|
priv enum Input {
  File(@fs.File)
  App(String)
}

///|
priv struct Source {
  input : Input
  rate : Int32
  frames : Int64
  // Each group needs its own seek cursor. Positional reads share one descriptor.
  reader : () -> async (Int64) -> Array[Int32]
}

///|
/// Probe the container magic rather than trusting a filename extension.
async fn Source::open(path : String) -> Source {
  let file = @fs.open(path, mode=ReadOnly)
  errdefer file.close()
  let magic = file.read_exactly_at(4, position=0L)
  if magic == b"fLaC" {
    let flac = FlacFile::open(file)
    return {
      input: File(file),
      rate: flac.info.rate,
      frames: flac.info.frames,
      reader: () => {
        let cursor = { ..flac, offset: flac.origin, }
        first => cursor.chunk(first)
      },
    }
  }
  let wav = Wav::read_header(file)
  {
    input: File(file),
    rate: wav.rate,
    frames: wav.frames,
    reader: () => first => wav.chunk(first),
  }
}

///|
fn Source::from_pcm(clip : PcmSource) -> Source raise {
  guard !clip.id.trim().is_empty() &&
    @utf8.encode(clip.id).length() <= 256 &&
    !clip.id.iter().any(c => c.is_control()) &&
    @core.playback_rates().contains(clip.sample_rate) &&
    clip.channels >= 1 &&
    clip.channels <= 8 &&
    clip.bit_depth is (16 | 24 | 32) &&
    clip.frames >= 1L &&
    clip.frames < 68719476736L else {
    fail("unsupported application PCM format, length or content id")
  }
  let id = "pcm:\{clip.sample_rate}:\{clip.channels}:\{clip.bit_depth}:\{clip.frames}:\{clip.id}"
  {
    input: App(id),
    rate: clip.sample_rate,
    frames: clip.frames,
    reader: () => {
      start => {
        pcm_chunk(
          clip.sample_rate,
          clip.channels,
          clip.bit_depth / 8,
          clip.frames,
          start,
          clip.read_at,
        )
      }
    },
  }
}

///|
fn Source::close(self : Source) -> Unit {
  if self.input is File(file) {
    file.close()
  }
}
