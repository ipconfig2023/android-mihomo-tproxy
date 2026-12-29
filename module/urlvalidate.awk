# Strict HTTPS subscription URL validator shared by the on-device airport registry.
# Reads exactly one URL from stdin (never from argv, which could expose tokens).
# Exit 0 = valid; exit 1 = invalid. No URL/token bytes are ever printed.
BEGIN {
  # Disable DOS CRLF text translation where supported (gawk on Windows);
  # Android/Linux builds ignore this compatibility assignment.
  BINMODE = 3
  # Read the entire stdin as one record, including any embedded/trailing
  # newlines. Control-A cannot be a valid URL character and only acts as a
  # separator to reject multi-record input.
  RS = "\001"
  MAX_URL_LEN = 2048
}
NR == 1 { URL = $0 }
NR > 1 { exit 1 }
END {
  if (NR != 1) exit 1
  s = URL
  if (length(s) < 12 || length(s) > MAX_URL_LEN) exit 1
  # Printable ASCII only: rejects raw CR/LF/TAB/space/C0/C1/DEL, non-ASCII
  # Unicode (including format characters such as U+200B/U+202E), and BOM.
  if (s !~ /^[!-~]+$/) exit 1
  if (index(s, "\"") || index(s, "<") || index(s, ">") || index(s, "\\") || index(s, "^") || index(s, "`") || index(s, "{") || index(s, "|") || index(s, "}")) exit 1
  if (s !~ /^https:\/\/[^\/?#]+/) exit 1
  u = toupper(s)
  if (u ~ /YOUR-AIRPORT\.EXAMPLE/ || u ~ /YOUR_SUBSCRIPTION_TOKEN/ || u ~ /__SUBSCRIPTION_URL/ || u ~ /YOUR_SUBSCRIPTION_URL/ || u ~ /YOUR_TOKEN_HERE/ || u ~ /REPLACE_WITH_/ || u ~ /CHANGE_ME/ || u ~ /PLACEHOLDER/ || u ~ /SUBSCRIPTION_TOKEN_HERE/) exit 1
  # Percent escapes in the entire URL must be complete hex bytes.
  t = s
  while (match(t, /%/)) {
    h = substr(t, RSTART + 1, 2)
    if (length(h) != 2 || h !~ /^[0-9A-Fa-f][0-9A-Fa-f]$/) exit 1
    t = substr(t, RSTART + 3)
  }
  rest = substr(s, 9)
  auth = rest
  if (match(rest, /[\/?#]/)) auth = substr(rest, 1, RSTART - 1)
  if (auth == "" || auth ~ /@/) exit 1
  host = auth
  port = ""
  if (substr(auth, 1, 1) == "[") {
    # Bracketed IPv6 literal with optional :port.
    if (!match(auth, /^\[[0-9A-Fa-f:.]+\](:[0-9]+)?$/)) exit 1
    closebr = index(auth, "]")
    host = substr(auth, 2, closebr - 2)
    if (closebr < length(auth)) port = substr(auth, closebr + 2)
    if (!valid_ipv6(host)) exit 1
  } else {
    if (auth ~ /^\[/ || auth ~ /\]/) exit 1
    colon = index(auth, ":")
    if (colon > 0) {
      if (index(substr(auth, colon + 1), ":")) exit 1
      host = substr(auth, 1, colon - 1)
      port = substr(auth, colon + 1)
    }
    if (!valid_host_or_ipv4(host)) exit 1
  }
  if (port != "") {
    if (port !~ /^[0-9]+$/ || length(port) > 5 || (port + 0) < 1 || (port + 0) > 65535) exit 1
  } else if (auth ~ /:$/) exit 1
  exit 0
}

function valid_host_or_ipv4(h,   n, labels, i, v, parts) {
  if (h == "" || length(h) > 253) return 0
  if (h ~ /\.$/) h = substr(h, 1, length(h) - 1)
  if (h == "") return 0
  # A numeric dotted host must be a canonical IPv4 address (no octet overflow,
  # no leading-zero ambiguity, exactly four octets).
  if (h ~ /^[0-9.]+$/) {
    n = split(h, parts, ".")
    if (n != 4) return 0
    for (i = 1; i <= 4; i++) {
      if (parts[i] !~ /^(0|[1-9][0-9]{0,2})$/) return 0
      if ((parts[i] + 0) > 255) return 0
    }
    return 1
  }
  n = split(h, labels, ".")
  for (i = 1; i <= n; i++) {
    if (labels[i] == "" || length(labels[i]) > 63) return 0
    if (labels[i] !~ /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$/) return 0
  }
  return 1
}

function valid_ipv6(h,   dbl, left, right, a, lc, rc, i, groups, total, maxg, g, parts, n) {
  if (h == "" || h !~ /^[0-9A-Fa-f:.]+$/) return 0
  if (index(h, ":::")) return 0
  dbl = index(h, "::")
  if (dbl > 0) {
    if (index(substr(h, dbl + 2), "::")) return 0
    left = substr(h, 1, dbl - 1)
    right = substr(h, dbl + 2)
    maxg = 7
  } else {
    left = h
    right = ""
    maxg = 8
  }
  lc = split(left, a, ":")
  if (left == "") lc = 0
  for (i = 1; i <= lc; i++) if (a[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
  rc = split(right, g, ":")
  if (right == "") rc = 0
  for (i = 1; i <= rc; i++) if (g[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
  total = lc + rc
  if (dbl > 0) {
    if (total > 7) return 0
  } else if (total != 8) return 0
  # Optional embedded IPv4 tail counts as two 16-bit groups.
  if (index(h, ".")) {
    tail = right != "" ? g[rc] : a[lc]
    if (!valid_ipv4_tail(tail)) return 0
    total++
    if (dbl > 0) { if (total > 7) return 0 } else if (total != 8) return 0
  }
  return 1
}

function valid_ipv4_tail(s,   p, n, i) {
  n = split(s, p, ".")
  if (n != 4) return 0
  for (i = 1; i <= 4; i++) {
    if (p[i] !~ /^(0|[1-9][0-9]{0,2})$/) return 0
    if ((p[i] + 0) > 255) return 0
  }
  return 1
}
