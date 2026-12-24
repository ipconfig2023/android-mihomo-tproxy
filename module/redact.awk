# Streaming redaction for daemon/core logs. Removes URL query strings (which
# may contain subscription tokens), common credential query parameters, bearer
# headers and the literal local API secret before text reaches disk.
BEGIN {
  secret = ""
  if (secfile != "") {
    while ((getline line < secfile) > 0) secret = secret line
    close(secfile)
  }
}
{
  gsub(/https?:\/\/[^\/@ "'"'"']+@/, "https://***@")
  gsub(/https?:\/\/[^?"'"'"' ]+\?[^"'"'"' ]+/, "https://[REDACTED_URL]")
  gsub(/(token|access_token|refresh_token|password|passwd|pwd|secret|key)=[^&"'"'"' ]+/, "***")
  gsub(/(Authorization|Proxy-Authorization):[[:space:]]*[Bb]earer[[:space:]]+[^[:space:]]+/, "Authorization: Bearer ***")
  gsub(/(Authorization|Proxy-Authorization):[[:space:]]*[Bb]asic[[:space:]]+[^[:space:]]+/, "Authorization: Basic ***")
  # Replace the API secret literally, never as a regex: secrets are restricted
  # to 32 hex characters, but this also keeps the filter safe if a legacy or
  # manually edited file contains regex metacharacters.
  if (secret != "") {
    out = ""
    rest = $0
    while ((idx = index(rest, secret)) > 0) {
      out = out substr(rest, 1, idx - 1) "***"
      rest = substr(rest, idx + length(secret))
    }
    $0 = out rest
  }
  print
  fflush()
}
