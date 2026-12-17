///|
/// Keep all HTTP credentials and URL resolution in this process. The host
/// decoder sees only the concatenated local media, never a playlist.
priv enum PlaylistFile {
  Variant(String)
  Segments(Array[String])
}

///|
fn media_link(base : String, uri : String) -> String raise {
  let origin = network_origin(base)
  guard !uri.is_empty() && !uri.has_prefix("//") && !uri.has_prefix("?") else {
    fail("invalid playlist URI")
  }
  let url = if is_network(uri) {
    uri
  } else if uri.has_prefix("/") {
    origin + uri
  } else {
    let path = match base.split_once("?") {
      Some((path, _)) => path.to_owned()
      None => base
    }
    guard !uri.split("/").next().unwrap().contains(":") &&
      path.length() > origin.length() &&
      path.rev_split_once("/") is Some((dir, _)) else {
      fail("invalid relative URI")
    }
    dir.to_owned() + "/" + uri
  }
  guard network_origin(url) == origin else {
    fail("cross-origin playlist entry")
  }
  url
}

///|
fn vod_playlist(base : String, manifest : String) -> PlaylistFile raise {
  let entries : Array[String] = []
  let mut variant : String? = None
  let mut stream = false
  let mut segment = false
  let mut end = false
  let mut count = 0
  let mut lines = 0
  for raw in manifest.split("\n") {
    lines += 1
    let line = raw.trim().to_owned()
    guard lines <= 8192 && line.length() <= 4096 else {
      fail("oversized playlist")
    }
    if lines == 1 {
      guard line == "#EXTM3U" else { fail("missing HLS header") }
      continue
    }
    if line.is_empty() {
      continue
    }
    if line.has_prefix("#EXT-X-STREAM-INF:") {
      guard !end && !stream && !segment && entries.is_empty() else {
        fail("invalid variant")
      }
      stream = true
    } else if line.has_prefix("#EXTINF:") {
      guard !end && !segment && !stream && variant is None else {
        fail("invalid segment")
      }
      segment = true
    } else if line.has_prefix("#EXT-X-MAP:") {
      guard entries.is_empty() &&
        !end &&
        !stream &&
        variant is None &&
        line.strip_prefix("#EXT-X-MAP:URI=\"") is Some(attr) &&
        attr.strip_suffix("\"") is Some(uri) &&
        !uri.contains("\"") else {
        fail("unsupported HLS initialization section")
      }
      entries.push(media_link(base, uri.to_owned()))
    } else if line == "#EXT-X-ENDLIST" {
      guard !stream && !segment && !end && count > 0 else {
        fail("invalid HLS ending")
      }
      end = true
    } else if line.has_prefix("#") {
      if line.has_prefix("#EXT-X-") &&
        !(line.has_prefix("#EXT-X-VERSION:") ||
        line.has_prefix("#EXT-X-TARGETDURATION:") ||
        line.has_prefix("#EXT-X-MEDIA-SEQUENCE:") ||
        line.has_prefix("#EXT-X-PROGRAM-DATE-TIME:") ||
        line.has_prefix("#EXT-X-PLAYLIST-TYPE:") ||
        line == "#EXT-X-INDEPENDENT-SEGMENTS" ||
        line == "#EXT-X-KEY:METHOD=NONE" ||
        line.has_prefix("#EXT-X-ALLOW-CACHE:")) {
        fail("unsupported HLS tag")
      }
    } else if stream {
      let url = media_link(base, line)
      if variant is None {
        variant = Some(url)
      }
      stream = false
    } else {
      guard segment && !end && count < 512 else {
        fail("unexpected playlist entry")
      }
      entries.push(media_link(base, line))
      count += 1
      segment = false
    }
  }
  guard !stream && !segment else { fail("missing HLS URI") }
  if variant is Some(url) {
    return Variant(url)
  }
  guard end else { fail("expected a finite HLS presentation") }
  Segments(entries)
}

///|
async fn read_manifest(url : String, path : String) -> PlaylistFile? {
  let file = @fs.open(path, mode=ReadOnly)
  defer file.close()
  let size = file.size()
  if size < 7L || file.read_exactly_at(7, position=0L) != b"#EXTM3U" {
    return None
  }
  guard size <= 1048576L else { fail("playlist too large") }
  Some(
    vod_playlist(
      url,
      @utf8.decode(file.read_exactly_at(size.to_int(), position=0L)),
    ),
  )
}

///|
async fn download_track(
  url : String,
  dir : String,
  headers : @http.Headers,
) -> String {
  let input = dir + "/input"
  fetch_audio(url, input, headers)
  guard read_manifest(url, input) is Some(list) else { return input }
  let segments = match list {
    Segments(entries) => entries
    Variant(link) => {
      let path = dir + "/variant"
      {
        let file = @fs.create(path, allow_existing=false, permission=0o600)
        defer file.close()
        ignore(fetch_into(link, file, headers, 1048576))
      }
      guard read_manifest(link, path) is Some(Segments(entries)) else {
        fail("expected media playlist")
      }
      entries
    }
  }
  let path = dir + "/media"
  let file = @fs.create(path, allow_existing=false, permission=0o600)
  defer file.close()
  let mut budget = 268435456
  for uri in segments {
    budget -= fetch_into(uri, file, headers, budget)
  }
  path
}
