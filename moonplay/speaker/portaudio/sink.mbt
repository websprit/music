///|
priv type Handle

///|
extern "c" fn open_device(index : Int32, rate : Int32, bits : Int32) -> Handle = "moonplay_pa_open"

///|
#borrow(handle)
extern "c" fn close_device(handle : Handle) -> Unit = "moonplay_pa_close"

///|
#borrow(handle)
extern "c" fn query(handle : Handle, key : Int32) -> Int32 = "moonplay_pa_query"

///|
#borrow(handle)
extern "c" fn device_name(handle : Handle, index : Int32) -> Bytes = "moonplay_pa_name"

///|
#borrow(handle, pcm)
extern "c" fn write(handle : Handle, pcm : Bytes, pos : Int32) -> Int32 = "moonplay_pa_write"

///|
fn checked_open(index : Int32, rate : Int32, bits : Int32) -> Handle raise {
  let handle = open_device(index, rate, bits)
  let rc = query(handle, 0)
  if rc < 0 {
    close_device(handle)
    fail("PortAudio unavailable or device open failed (\{rc})")
  }
  handle
}

///|
/// Enumerate only stereo output devices, without opening an audio stream.
pub fn devices() -> Array[Json] raise {
  let handle = checked_open(-1, 0, 0)
  defer close_device(handle)
  let result : Array[Json] = []
  let preferred = query(handle, 2)
  for i in 0..<query(handle, 1) {
    let raw = device_name(handle, i)
    if !raw.is_empty() {
      let name = @utf8.decode(raw) catch { _ => "Output \{i}" }
      result.push({
        "index": Json(i),
        "name": Json(name),
        "default": Json(i == preferred),
      })
    }
  }
  result
}

///|
pub struct Sink {
  priv mut handle : Handle
  priv mut generation : Int32
  priv format : @core.AudioFormat
}

///|
/// The native callback copies samples from a bounded ring. All application
/// control, decoding and allocation stays on the event-loop thread.
pub fn Sink::open(
  format : @core.AudioFormat,
  index~ : Int32 = -1,
) -> Sink raise {
  guard format.is_playable() && index >= -1 else {
    fail("bad PortAudio format or index")
  }
  let handle = checked_open(index, format.sample_rate, format.bit_depth)
  { handle, format, generation: 0, }
}

///|
pub fn Sink::queued_frames(self : Sink) -> Int32? {
  let n = query(self.handle, 3)
  if n < 0 {
    None
  } else {
    Some(n)
  }
}

///|
pub fn Sink::underruns(self : Sink) -> Int32 {
  query(self.handle, 4)
}

///|
pub fn Sink::clear(self : Sink) -> Unit raise {
  self.generation += 1
  guard query(self.handle, 5) >= 0 else { fail("PortAudio reset failed") }
}

///|
pub fn Sink::close(self : Sink) -> Unit {
  self.generation += 1
  close_device(self.handle)
}

///|
/// A bad index or unavailable device leaves the current stream untouched.
pub fn Sink::switch_device(self : Sink, index : Int32) -> Unit raise {
  let other = Sink::open(self.format, index~)
  self.close()
  self.handle = other.handle
}

///|
pub async fn Sink::write(self : Sink, data : BytesView) -> Unit {
  ignore(self.format.pcm_frames(data))
  let bytes = data.to_owned()
  let generation = self.generation
  @async.with_timeout(2000, () => {
    let mut pos = 0
    while pos < bytes.length() && generation == self.generation {
      let n = write(self.handle, bytes, pos)
      guard n >= 0 else { fail("PortAudio device stopped") }
      if n == 0 {
        @async.sleep(1)
      } else {
        pos += n
      }
    }
  })
}

///|
pub async fn Sink::drain(self : Sink) -> Unit {
  let generation = self.generation
  @async.with_timeout(2000, () => {
    while generation == self.generation && query(self.handle, 6) > 0 {
      @async.sleep(2)
    }
    if generation == self.generation {
      let n = self.queued_frames().unwrap_or(0)
      @async.sleep(
        (n * 1000 / self.format.sample_rate).max(query(self.handle, 7) / 1000) +
        5,
      )
    }
  })
}
