///|
/// The page contains no server data. The API still checks the control token
/// and Origin on every request. Scripts, styles and microphone processing
/// are separate resources so no unsafe inline code is needed.
async fn web_asset(path : String, conn : @http.ServerConnection) -> Unit {
  let (mime, data) = match path {
    "/ui/app.css" => ("text/css", web_styles())
    "/ui/app.js" => ("text/javascript", web_app())
    "/ui/mic.js" => ("text/javascript", web_recorder())
    _ => ("text/html", web_page())
  }
  conn.send_response(200, "OK", extra_headers={
    "Content-Type": mime + "; charset=utf-8",
    "Cache-Control": "no-cache",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "default-src 'none'; connect-src 'self'; img-src 'self' blob:; script-src 'self'; style-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
    "Permissions-Policy": "microphone=(self), camera=()",
  })
  conn.write(data)
}
