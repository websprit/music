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
  Source::sampled(File(file), wav.rate, wav.frames, (first, n) => {
    wav.chunk(first, count=n)
  })
}

///|
fn Source::from_pcm(clip : PcmSource) -> Source raise {
  guard !clip.id.trim().is_empty() &&
    @utf8.encode(clip.id).length() <= 256 &&
    !clip.id.iter().any(c => c.is_control()) &&
    input_rate(clip.sample_rate) &&
    clip.channels >= 1 &&
    clip.channels <= 8 &&
    clip.bit_depth is (16 | 24 | 32) &&
    clip.frames >= 1L &&
    clip.frames < 68719476736L else {
    fail("unsupported application PCM format, length or content id")
  }
  let id = "pcm:\{clip.sample_rate}:\{clip.channels}:\{clip.bit_depth}:\{clip.frames}:\{clip.id}"
  Source::sampled(App(id), clip.sample_rate, clip.frames, (start, n) => {
    pcm_chunk(
      n,
      clip.channels,
      clip.bit_depth / 8,
      clip.frames,
      start,
      clip.read_at,
    )
  })
}

///|
fn Source::sampled(
  input : Input,
  rate : Int32,
  frames : Int64,
  read : async (Int64, Int32) -> Array[Int32],
) -> Source {
  if rate % 50 == 0 {
    return {
      input,
      rate,
      frames,
      reader: () => first => read(first, rate / 50),
    }
  }
  let hz = rate.to_int64()
  let total = (frames * 48000L + hz - 1L) / hz
  {
    input,
    rate: 48000,
    frames: total,
    reader: () => {
      let mut lane = Packetizer::new(rate)
      let mut next = 0L
      let mut from = 0L
      first => {
        if next != first {
          let pos = first % total * hz
          from = pos / 48000L
          lane = Packetizer::new(rate, phase=(pos % 48000L).to_int())
        }
        let n = lane.count()
        next = -1L
        let block = read(from, n)
        next = first + 960L
        from += n.to_int64()
        lane.convert(block)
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

///|
/// Input rates are independent of the formats available to each receiver.
fn input_rate(rate : Int32) -> Bool {
  rate >= 8000 && rate <= 384000
}
