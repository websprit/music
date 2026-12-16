///|
priv struct Access {
  control : String?
  device : String?
}

///|
fn is_local(addr : @socket.Addr) -> Bool {
  if addr.is_ipv6() {
    addr.to_string().has_prefix("[::1]:")
  } else {
    addr.ip() >> 24 == 127U
  }
}

///|
fn Access::new(
  http : @socket.Addr,
  udp : @socket.Addr,
  control : String?,
  device : String?,
) -> Access raise {
  if (!is_local(http) || !is_local(udp)) && control is None {
    fail("a control token is required for a non-loopback address")
  }
  let control = match control {
    None => None
    Some(token) => Some(@transport.bearer(token))
  }
  let device = match device {
    None => control
    Some(token) => Some(@transport.bearer(token))
  }
  { control, device, }
}

///|
/// All code units of equal-length secrets are compared before returning.
fn matches_header(expected : String?, actual : String?) -> Bool {
  guard expected is Some(a) else { return true }
  guard actual is Some(b) && a.length() == b.length() else { return false }
  let mut diff = 0
  for i in 0..<a.length() {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}

///|
fn Access::authorized(self : Access, req : @http.Request) -> Bool {
  let token = if req.path == @core.WS_PATH { self.device } else { self.control }
  matches_header(token, req.headers.get("authorization"))
}

///|
fn same_origin(req : @http.Request) -> Bool {
  guard req.headers.get("origin") is Some(origin) else { return true }
  guard req.headers.get("host") is Some(host) else { return false }
  let domain = host.to_lower()
  let origin = origin.to_lower()
  origin == "http://" + domain ||
  origin == "https://" + domain ||
  (
    req.path == @core.WS_PATH &&
    (origin == "ws://" + domain || origin == "wss://" + domain)
  )
}
