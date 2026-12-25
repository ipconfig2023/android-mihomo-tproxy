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
  # Proxy/share URIs carry credentials in argv-style userinfo or base64 blobs.
  # Redact the entire URI, never just the password-looking part.
  gsub(/(vless|vmess|ss|ssr|trojan|socks5?|socks4a?|hysteria2?|hy2|tuic|anytls|wireguard|wg):\/\/[^[:space:]"'"'"']+/, "[REDACTED_URI]")
  # Any other scheme using userinfo://user:pass@host is also scrubbed whole.
  gsub(/[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\/[:space:]"'"'"']+@[^[:space:]"'"'"']*/, "[REDACTED_URI]")
  gsub(/(token|access_token|refresh_token|password|passwd|pwd|secret|key)=[^&"'"'"' ]+/, "***")
  gsub(/(Authorization|Proxy-Authorization):[[:space:]]*[Bb]earer[[:space:]]+[^[:space:]]+/, "Authorization: Bearer ***")
  gsub(/(Authorization|Proxy-Authorization):[[:space:]]*[Bb]asic[[:space:]]+[^[:space:]]+/, "Authorization: Basic ***")
  # Vendor-specific authentication fields seen in logs. Structured API/YAML
  # output never reaches callers; this is defence for free-form core logs.
  gsub(/"(client[-_]id|client[-_]secret|private[-_]key|pre[-_]shared[-_]key|auth[-_]str|obfs[-_]password|access[-_]key|secret[-_]key|api[-_]key|session[-_]token|credential|credentials|cookie|set-cookie)"[[:space:]]*:[[:space:]]*"[^"]*"/, "\"[REDACTED_FIELD]\"")
  gsub(/"(client[-_]id|client[-_]secret|private[-_]key|pre[-_]shared[-_]key|auth[-_]str|obfs[-_]password|access[-_]key|secret[-_]key|api[-_]key|session[-_]token|credential|credentials|cookie|set-cookie)"[[:space:]]*:[[:space:]]*[^,}[:space:]]+/, "\"[REDACTED_FIELD]\"")
  gsub(/(^|[-[:space:]{,])(client[-_]id|client[-_]secret|private[-_]key|pre[-_]shared[-_]key|auth[-_]str|obfs[-_]password|access[-_]key|secret[-_]key|api[-_]key|session[-_]token|credential|credentials|cookie|set-cookie)[[:space:]]*:[[:space:]]*[^,}[:space:]]+/, "[REDACTED_FIELD]")
  gsub(/(client[-_]id|client[-_]secret|private[-_]key|pre[-_]shared[-_]key|auth[-_]str|obfs[-_]password|access[-_]key|secret[-_]key|api[-_]key|session[-_]token|credential|credentials|cookie|set-cookie)=[^&"'"'"' ]+/, "[REDACTED_FIELD]")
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
