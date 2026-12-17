///|
/// This is a public instance identifier for hello and discovery. It is
/// independent of the media state and grants no access to the application.
#warnings("-alert_internal")
async fn stable_id(path : String) -> String {
  guard !path.trim().is_empty() else { fail("empty identity path") }
  if state_exists(path) {
    let file = @fs.open(path, mode=ReadOnly)
    defer file.close()
    guard file.size() <= 256L &&
      @json.parse(
        @utf8.decode(read_bounded(file, 256)),
        reject_duplicate_keys=true,
      )
      is { "format": "moonplay-id-v1", "server_id": String(id), .. } &&
      id.length() == 43 &&
      id
      .iter()
      .all(c => {
        c.is_ascii_alphabetic() || c.is_ascii_digit() || c == '-' || c == '_'
      }) else {
      fail("invalid public instance ID")
    }
    return id
  }
  let id = @base64.encode(@tls.rand_bytes(32), padding=false, url_safe=true)
  let record : Json = { "format": "moonplay-id-v1", "server_id": Json(id) }
  let tmp = path + "." + id + ".tmp"
  let file = @fs.create(tmp, allow_existing=false, permission=0o600)
  errdefer @fs.remove(tmp, allow_missing=true)
  {
    defer file.close()
    file.write(@utf8.encode(record.stringify() + "\n"))
    file.sync()
  }
  @fs.rename(tmp, path, replace=false)
  id
}
