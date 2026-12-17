///|
/// Counters span attempts. The first and last PTS can belong to different
/// server clock epochs if the sender was restarted.
priv struct Progress {
  mut retries : Int32
  mut chunks : Int32
  mut frames : Int64
  mut bytes : Int64
  mut first : Int64
  mut last : Int64
  mut hard_adjustments : Int32
  mut udp_samples : Int32
  mut ws_samples : Int32
}

///|
fn Progress::new() -> Progress {
  {
    retries: 0,
    chunks: 0,
    frames: 0L,
    bytes: 0L,
    first: 0L,
    last: 0L,
    hard_adjustments: 0,
    udp_samples: 0,
    ws_samples: 0,
  }
}

///|
priv suberror SessionError {
  OutputFailed(Error)
  ClockTimeout
  DuplicateClient(String)
  SenderUnavailable
}

///|
/// Only transport interruptions and a still-closing old session are
/// retryable. Never retry a refused credential or a local audio I/O error.
fn retryable(err : Error) -> Bool {
  match err {
    @os_error.OSError(_)
    | @io.ReaderClosed
    | @async.TimeoutError
    | @socket.ResolveHostnameError(_)
    | ClockTimeout
    | SenderUnavailable
    | DuplicateClient(_) => true
    @websocket.ConnectionClosed(GoingAway | Abnormal | InternalError, _) => true
    @websocket.HandshakeRejected(_, response) =>
      response.code is (502 | 503 | 504)
    _ => false
  }
}

///|
fn retry_delay(failures : Int32) -> Int32 {
  1000 << failures.clamp(min=0, max=3)
}

///|
fn Player::reset_session(self : Player, progress : Progress) -> Unit raise {
  self.clear()
  self.format = None
  self.flac = None
  progress.udp_samples += self.sync.udp_samples
  progress.ws_samples += self.sync.ws_samples
  self.sync = Sync::new()
}
