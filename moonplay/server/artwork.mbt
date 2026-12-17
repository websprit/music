///|
priv struct Artwork {
  data : Bytes
  id : String
  format : String
  width : Int32
  height : Int32
}

///|
const ARTWORK_LIMIT = 4194304

///|
/// Read the dimensions without inflating a cover into a bitmap. Some files
/// lack a usable SOF header, in which case zero means unknown dimensions.
fn Artwork::parse(data : Bytes) -> Artwork? {
  guard data.length() <= ARTWORK_LIMIT else { return None }
  let digest = @crypto.SHA256::new()
  digest.update(data)
  let id = @hex.encode(Bytes::from_array(digest.finalize()))
  if data[:]
    is [
      0x89,
      0x50,
      0x4e,
      0x47,
      13,
      10,
      26,
      10,
      u32be(13),
      0x49,
      0x48,
      0x44,
      0x52,
      u32be(w),
      u32be(h),
      ..,
    ] {
    guard w <= 65535U && h <= 65535U else { return None }
    return Some({
      data,
      id,
      format: "png",
      width: w.reinterpret_as_int(),
      height: h.reinterpret_as_int(),
    })
  }
  guard data[:] is [0xff, 0xd8, 0xff, ..] else { return None }
  let mut offset = 2
  while data[offset:] is [0xff, marker, u16be(len), ..] &&
        len >= 2 &&
        offset + 2 + len.reinterpret_as_int() <= data.length() {
    if marker == 0xda || marker == 0xd9 {
      break
    }
    if marker
      is (0xc0
      | 0xc1
      | 0xc2
      | 0xc3
      | 0xc5
      | 0xc6
      | 0xc7
      | 0xc9
      | 0xca
      | 0xcb
      | 0xcd
      | 0xce
      | 0xcf) &&
      len >= 7 &&
      data[offset + 5:] is [u16be(h), u16be(w), ..] {
      return Some({
        data,
        id,
        format: "jpeg",
        width: w.reinterpret_as_int(),
        height: h.reinterpret_as_int(),
      })
    }
    offset += len.reinterpret_as_int() + 2
  }
  Some({ data, id, format: "jpeg", width: 0, height: 0, })
}

///|
async fn Media::sidecar(self : Media, file : String) -> String? {
  guard self.root is Some(_) else { return None }
  let audio = @path.Path(file)
  let dir = audio.dirname().to_string()
  let name = audio.basename()
  let stem = name[:name.length() - audio.extname().length()].to_owned()
  for base in [stem, "cover", "Cover", "folder", "Folder", "front", "Front"] {
    for ext in [".jpg", ".jpeg", ".png"] {
      let candidate = dir + "/" + base + ext
      if @fs.exists(candidate) &&
        @fs.kind(candidate, follow_symlink=false) == Regular &&
        @fs.file_size(candidate) <= ARTWORK_LIMIT.to_int64() {
        return Some(self.resolve_file(candidate))
      }
    }
  }
  None
}

///|
async fn Media::cover(
  self : Media,
  file : String,
  tags : Json,
  sidecar~ : Bool,
) -> Artwork? {
  try {
    if sidecar && self.sidecar(file) is Some(path) {
      let image = @fs.open(path, mode=ReadOnly)
      defer image.close()
      if Artwork::parse(read_bounded(image, ARTWORK_LIMIT)) is Some(cover) {
        return Some(cover)
      }
    }
    if self.picture is Some(read) &&
      (self.probe is None || tags is { "embedded_artwork": true, .. }) {
      return Artwork::parse(read(file))
    }
    None
  } catch {
    e => {
      if @async.is_being_cancelled() {
        raise e
      }
      None
    }
  }
}

///|
fn Artwork::channel(self : Artwork, channels : Array[Json]) -> Int32? {
  if channels.is_empty() {
    return Some(0)
  }
  let mut fallback = None
  for i in 0..<channels.length().min(4) {
    guard channels[i]
      is { "source": String(source), "format": String(format), .. } &&
      source != "none" &&
      (
        format.to_lower() == self.format ||
        (format == "jpg" && self.format == "jpeg")
      ) else {
      continue
    }
    let width = match channels[i] {
      { "media_width": Number(w, ..), .. } | { "width": Number(w, ..), .. } =>
        w.to_int()
      _ => 0
    }
    let height = match channels[i] {
      { "media_height": Number(h, ..), .. } | { "height": Number(h, ..), .. } =>
        h.to_int()
      _ => 0
    }
    if (width > 0 && self.width > width) || (height > 0 && self.height > height) {
      continue
    }
    if channels[i] is { "max_bytes": Number(limit, ..), .. } &&
      limit > 0.0 &&
      self.data.length().to_double() > limit {
      continue
    }
    if source == "album" {
      return Some(i)
    }
    if fallback is None {
      fallback = Some(i)
    }
  }
  fallback
}

///|
fn Player::send_artwork(self : Player, cover : Artwork?, now : Int64) -> Unit {
  guard self.roles.contains("artwork@v1") && !self.closed else { return }
  guard cover is Some(art) && art.channel(self.artwork_channels) is Some(slot) else {
    self.send_control({
      kind: "stream/clear",
      payload: { "roles": ["artwork"] },
    })
    return
  }
  self.send_control({
    kind: "stream/start",
    payload: {
      "artwork": {
        "channels": [
          {
            "source": "album",
            "format": Json(art.format),
            "width": Json(art.width),
            "height": Json(art.height),
          },
        ],
      },
    },
  })
  let frame : @core.Frame = {
    kind: (8 + slot).to_byte(),
    timestamp_us: now,
    payload: art.data[:],
  }
  if !(self.out.try_put(Binary(frame.encode())) catch { _ => false }) {
    self.stop()
  }
}

///|
async fn reply_artwork(conn : @http.ServerConnection, art : Artwork?) -> Unit {
  guard art is Some(cover) else { return conn.send_response(404, "Not Found") }
  conn.send_response(200, "OK", extra_headers={
    "Content-Type": "image/" + cover.format,
    "X-Content-Type-Options": "nosniff",
    "Cache-Control": "private, no-cache",
  })
  conn.write(cover.data)
}
