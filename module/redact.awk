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
  if (secret != "") gsub(secret, "***")
  print
  fflush()
}
