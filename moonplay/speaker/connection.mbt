///|
/// Browse the current IPv4 interface on each outbound attempt. Advertised
/// names and public IDs select an endpoint but do not authorize credentials.
/// With a token, accept must independently approve the destination address.
pub(all) struct AutoDiscovery {
  interface_ip : () -> String
  name_filter : String?
  server_id : String?
  accept : ((@discovery.Endpoint) -> Bool)?
}

///|
fn AutoDiscovery::select(
  self : AutoDiscovery,
  found : Array[@discovery.Endpoint],
  previous : String?,
  authenticated : Bool,
) -> @discovery.Endpoint raise {
  let pin = if self.server_id is Some(_) { self.server_id } else { previous }
  let mut selected = None
  for ep in found {
    guard ep.server_id is Some(id) && ep.path == @core.WS_PATH else { continue }
    if pin is Some(target) && target != id {
      continue
    }
    if self.name_filter is Some(filter) && !ep.name.contains(filter) {
      continue
    }
    if authenticated {
      guard ep.auth == "bearer" && self.accept is Some(_) else { continue }
    } else if ep.auth != "none" {
      continue
    }
    if self.accept is Some(check) && !check(ep) {
      continue
    }
    // Never switch to an arbitrary responder, even on a duplicate public ID.
    guard selected is None else { raise SenderUnavailable }
    selected = Some(ep)
  }
  guard selected is Some(ep) else { raise SenderUnavailable }
  ep
}

///|
/// A change in the host's generation cancels discovery, a live session or
/// backoff alike. Negative generations suspend networking while offline.
async fn[X] while_online(
  current : (() -> Int32)?,
  generation : Int32,
  run : async () -> X,
) -> X? {
  guard current is Some(read) else { return Some(run()) }
  @async.any([
    () => Some(run()),
    () => {
      while read() == generation {
        @async.sleep(40)
      }
      None
    },
  ])
}

///|
priv struct SpeakerStore {
  path : String
  client_id : String
  lock : @fs.File
  mut saved : (String, Int32, Json)?
}

///|
fn SpeakerStore::close(self : SpeakerStore) -> Unit {
  self.lock.unlock()
  self.lock.close()
}

///|
async fn SpeakerStore::open(
  path : String,
  client_id : String,
  player : Player,
) -> SpeakerStore {
  guard !path.trim().is_empty() else { fail("empty speaker state path") }
  let lock = @fs.open(
    path + ".lock",
    mode=ReadWrite,
    create_mode=OpenOrCreate,
    permission=0o600,
  )
  errdefer lock.close()
  guard lock.try_lock(Exclusive) else {
    fail("speaker state is already in use")
  }
  let store = { path, client_id, lock, saved: None, }
  let kind = @fs.kind(path, follow_symlink=false) catch {
    @os_error.OSError(_) as err if err.is_ENOENT() => return store
    err => raise err
  }
  guard kind == Regular else { fail("expected regular speaker state") }
  let file = @fs.open(path, mode=ReadOnly)
  defer file.close()
  let size = file.size()
  guard size > 0L && size <= 65536L else { fail("invalid speaker state size") }
  let data = @json.parse(
    @utf8.decode(file.read_exactly(size.to_int())),
    reject_duplicate_keys=true,
  )
  guard data
    is {
      "format": "moonplay-speaker-v1",
      "client_id": String(id),
      "server_id": String(sender),
      "acoustic_delay_us": delay,
      "room_eq": eq,
      ..
    } &&
    id == client_id &&
    !sender.trim().is_empty() &&
    @utf8.encode(sender).length() <= 128 &&
    !sender.iter().any(c => c.is_control()) &&
    eq is Object(_) else {
    fail("invalid speaker state")
  }
  let us : Int32 = @json.from_json(delay)
  guard us >= 0 && us <= 5000000 else { fail("invalid speaker delay") }
  player.configure_eq(eq, 48000)
  player.output.command(AcousticDelay(us), 0)
  player.last_sender = Some(sender)
  store.saved = Some((sender, us, eq))
  store
}

///|
/// Only public identity and device calibration survive a restart. Do not
/// persist credentials, transport addresses, media keys or group membership.
async fn SpeakerStore::save(self : SpeakerStore, player : Player) -> Unit {
  guard player.last_sender is Some(id) else { return }
  let delay = player.output.acoustic_delay_us
  let eq = player.room_eq
  let snapshot = (id, delay, eq)
  if self.saved == Some(snapshot) {
    return
  }
  let record : Json = {
    "format": "moonplay-speaker-v1",
    "client_id": Json(self.client_id),
    "server_id": Json(id),
    "acoustic_delay_us": Json(delay),
    "room_eq": eq,
  }
  let data = @utf8.encode(record.stringify() + "\n")
  guard data.length() <= 65536 else { fail("speaker state too large") }
  let tmp = "\{self.path}.\{@transport.now_us()}.tmp"
  let file = @fs.create(tmp, allow_existing=false, permission=0o600)
  errdefer @fs.remove(tmp, allow_missing=true)
  {
    defer file.close()
    file.write(data)
    file.sync()
  }
  @fs.rename(tmp, self.path, replace=self.saved is Some(_))
  self.saved = Some(snapshot)
}

///|
async fn SpeakerStore::checkpoint(self : SpeakerStore, player : Player) -> Unit {
  @async.protect_from_cancel(() => self.save(player)) catch {
    err => raise OutputFailed(err)
  }
}
