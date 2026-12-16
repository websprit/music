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
