///|
/// An explicit empty token is a configuration error. Reject whitespace and
/// header separators before handing a secret to the HTTP client.
pub fn bearer(token : String) -> String raise {
  guard token.length() > 0 &&
    token.length() <= 4096 &&
    token.iter().all(c => c.is_ascii_graphic()) else {
    fail("invalid Bearer token")
  }
  "Bearer " + token
}

///|
/// All code units of equal-length secrets are compared before returning.
pub fn matches_header(expected : String?, actual : String?) -> Bool {
  guard expected is Some(a) else { return true }
  guard actual is Some(b) && a.length() == b.length() else { return false }
  let mut diff = 0
  for i in 0..<a.length() {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}
