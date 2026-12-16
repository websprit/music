///|
priv type Handle

///|
#borrow(name)
extern "c" fn open_device(name : Bytes, rate : Int32, bits : Int32) -> Handle = "moonplay_alsa_open"

///|
#borrow(handle)
extern "c" fn status(handle : Handle) -> Int32 = "moonplay_alsa_status"

///|
#borrow(handle, data)
extern "c" fn write_pcm(handle : Handle, data : Bytes, offset : Int32) -> Int32 = "moonplay_alsa_write"

///|
#borrow(handle)
extern "c" fn drain(handle : Handle) -> Int32 = "moonplay_alsa_drain"

///|
#borrow(handle)
extern "c" fn close_device(handle : Handle) -> Unit = "moonplay_alsa_close"

///|
#borrow(handle)
extern "c" fn device_delay(handle : Handle) -> Int32 = "moonplay_alsa_delay"

///|
#borrow(handle)
extern "c" fn clear_pcm(handle : Handle) -> Int32 = "moonplay_alsa_clear"

///|
#borrow(handle)
extern "c" fn recoveries(handle : Handle) -> Int32 = "moonplay_alsa_recoveries"

///|
pub struct Sink {
  priv mut generation : Int32
  priv mut has_delay : Bool
  priv handle : Handle
  priv format : @core.AudioFormat
}

///|
/// Open a Linux ALSA device. No device is opened by default.
pub fn Sink::open(name : String, format : @core.AudioFormat) -> Sink raise {
  guard format.is_playable() && !name.is_empty() && !name.contains("\u0000") else {
    fail("invalid ALSA device name or PCM format")
  }
  let handle = open_device(
    @utf8.encode(name) + b"\x00",
    format.sample_rate,
    format.bit_depth,
  )
  let code = status(handle)
  guard code >= 0 else {
    fail(
      "ALSA open failed (\{code}), check Linux ALSA support, PCM name and format",
    )
  }
  { handle, format, generation: 0, has_delay: false, }
}

///|
/// Yield the event loop while the device buffer is full.
pub async fn Sink::write(self : Sink, data : BytesView) -> Unit {
  ignore(self.format.pcm_frames(data))
  let generation = self.generation
  let bytes = data.to_owned()
  @async.with_timeout(2000, () => {
    let mut pos = 0
    while pos < bytes.length() && generation == self.generation {
      let n = write_pcm(self.handle, bytes, pos)
      if n < 0 {
        fail("ALSA write failed (\{n})")
      }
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
  @async.with_timeout(2000, () => {
    for ;; {
      let n = drain(self.handle)
      if n < 0 {
        fail("ALSA drain failed (\{n})")
      }
      if n > 0 {
        break
      }
      @async.sleep(1)
    }
  })
}

///|
pub fn Sink::close(self : Sink) -> Unit {
  close_device(self.handle)
}

///|
/// A null device always reports zero. Once a real queue has been observed,
/// however, zero is meaningful and the speaker needs to prime the DAC again.
pub fn Sink::queued_frames(self : Sink) -> Int32? {
  let frames = device_delay(self.handle)
  if frames > 0 {
    self.has_delay = true
  }
  if frames >= 0 && self.has_delay {
    Some(frames)
  } else {
    None
  }
}

///|
pub fn Sink::clear(self : Sink) -> Unit raise {
  self.generation += 1
  let rc = clear_pcm(self.handle)
  guard rc >= 0 else { fail("ALSA flush failed (\{rc})") }
}

///|
pub fn Sink::recoveries(self : Sink) -> Int32 {
  recoveries(self.handle)
}
