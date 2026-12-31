# Build a strictly allowlisted node snapshot from mihomo API responses.
# Input file 1: GET /proxies           (groups and selected route "now" links)
# Input file 2: GET /providers/proxies (real proxy objects with type/alive/history)
# Output contains only selected route names and node name/type/region/delay/alive.
# Raw JSON objects, credentials, URLs, provider metadata and timestamps are never emitted.
FNR == 1 { FILE_COUNT++ }
FILE_COUNT == 1 { GROUPS_DOC = GROUPS_DOC $0 "\n" }
FILE_COUNT == 2 { PROVIDERS_DOC = PROVIDERS_DOC $0 "\n" }
END {
  S = GROUPS_DOC; N = length(S); P = 1
  parse_groups_document()
  S = PROVIDERS_DOC; N = length(S); P = 1
  parse_providers_document()
  if (GROUP_COUNT == 0 || NODE_COUNT == 0) exit 4

  printf "{\"main\":%s,\"auto\":%s,\"fast\":%s,\"failover\":%s,\"ai\":%s,\"providers\":[", route_json("🔰 节点选择"), route_json("♻️ 稳定回退"), route_json("⚡ 低延迟自动"), route_json("🚥 故障转移"), route_json("🤖 人工智能")
  psep = ""
  for (i = 1; i <= PROVIDER_ORDER_COUNT; i++) {
    p = PROVIDER_NAMES[i]
    printf "%s{\"id\":\"%s\",\"count\":%d,\"alive\":%d}", psep, jesc(p), PROVIDER_COUNT[p], PROVIDER_ALIVE[p]
    psep = ","
  }
  printf "],\"nodes\":["
  sep = ""
  for (i = 1; i <= NODE_COUNT; i++) {
    key = NODE_KEYS[i]; obj = NODE_ENTRY[key]; name = NODE_RAW_NAME[key]; prov = NODE_PROVIDER_ID[key]; typ = get_str(obj, "type")
    if (!is_node(typ)) continue
    delay = get_delay(obj)
    alive = get_bool(obj, "alive")
    printf "%s{\"id\":\"%s\",\"provider\":\"%s\",\"name\":\"%s\",\"type\":\"%s\",\"region\":\"%s\",\"delay\":%d,\"alive\":%s,\"hasHistory\":%s}", sep, jesc(NODE_QUALIFIED[key]), jesc(prov), jesc(name), jesc(typ), jesc(region_of(name)), delay, alive, (delay >= 0 ? "true" : "false")
    sep = ","
  }
  print "]}"
}

function skip_ws() {
  while (P <= N) {
    c = substr(S, P, 1)
    if (c == " " || c == "\t" || c == "\r" || c == "\n") P++
    else break
  }
}

function pstr(   out, c, e, hex4, cp) {
  out = ""; P++
  while (P <= N) {
    c = substr(S, P, 1)
    if (c == "\"") { P++; return out }
    if (c == "\\") {
      e = substr(S, P + 1, 1); P += 2
      if (e == "n") out = out "\n"
      else if (e == "r") out = out "\r"
      else if (e == "t") out = out "\t"
      else if (e == "b") out = out "\b"
      else if (e == "f") out = out "\f"
      else if (e == "u") {
        hex4 = substr(S, P, 4); P += 4
        cp = hexval4(hex4)
        if (cp >= 0 && cp <= 127) out = out sprintf("%c", cp)
        else out = out "\\u" hex4
      }
      else out = out e
    } else { out = out c; P++ }
  }
  return out
}

function skip_value(   c, open_ch, close_ch, depth) {
  skip_ws(); c = substr(S, P, 1)
  if (c == "\"") { pstr(); return }
  if (c == "{" || c == "[") {
    open_ch = c; close_ch = (c == "{") ? "}" : "]"; depth = 0
    while (P <= N) {
      c = substr(S, P, 1)
      if (c == "\"") { pstr(); continue }
      if (c == open_ch) depth++
      else if (c == close_ch) { depth--; P++; if (depth == 0) return; continue }
      P++
    }
    return
  }
  while (P <= N) {
    c = substr(S, P, 1)
    if (c == "," || c == "}" || c == "]") return
    P++
  }
}

function parse_groups_document(   key, start, val) {
  skip_ws()
  if (substr(S, P, 1) != "{") exit 1
  P++
  while (P <= N) {
    skip_ws()
    if (substr(S, P, 1) == "}") { P++; return }
    if (substr(S, P, 1) != "\"") exit 2
    key = pstr(); skip_ws()
    if (substr(S, P, 1) != ":") exit 3
    P++; skip_ws()
    if (key != "proxies" || substr(S, P, 1) != "{") { skip_value() }
    else {
      P++
      while (P <= N) {
        skip_ws()
        if (substr(S, P, 1) == "}") { P++; break }
        if (substr(S, P, 1) != "\"") exit 5
        key = pstr(); skip_ws()
        if (substr(S, P, 1) != ":") exit 6
        P++; skip_ws(); start = P
        skip_value(); val = substr(S, start, P - start)
        GROUP_COUNT++; ENTRY[key] = val
        skip_ws()
        if (substr(S, P, 1) == ",") { P++; continue }
        if (substr(S, P, 1) == "}") { P++; break }
        exit 7
      }
    }
    skip_ws()
    if (substr(S, P, 1) == ",") { P++; continue }
    if (substr(S, P, 1) == "}") { P++; return }
  }
}

function parse_providers_document(   key) {
  skip_ws()
  if (substr(S, P, 1) != "{") exit 8
  P++
  while (P <= N) {
    skip_ws()
    if (substr(S, P, 1) == "}") { P++; return }
    if (substr(S, P, 1) != "\"") exit 9
    key = pstr(); skip_ws()
    if (substr(S, P, 1) != ":") exit 10
    P++; skip_ws()
    if (key == "providers" && substr(S, P, 1) == "{") parse_provider_map()
    else skip_value()
    skip_ws()
    if (substr(S, P, 1) == ",") { P++; continue }
    if (substr(S, P, 1) == "}") { P++; return }
  }
}

function parse_provider_map(   key, start, val) {
  P++
  while (P <= N) {
    skip_ws()
    if (substr(S, P, 1) == "}") { P++; return }
    if (substr(S, P, 1) != "\"") exit 11
    key = pstr(); skip_ws()
    if (substr(S, P, 1) != ":") exit 12
    P++; skip_ws(); start = P
    skip_value(); val = substr(S, start, P - start)
    # Only HTTP subscription providers hold real proxy nodes. Compatible
    # providers represent proxy groups and are intentionally ignored.
    if (val ~ /"vehicleType"[ \t\r\n]*:[ \t\r\n]*"HTTP"/) parse_provider_value(val, key)
    skip_ws()
    if (substr(S, P, 1) == ",") { P++; continue }
    if (substr(S, P, 1) == "}") { P++; return }
    exit 13
  }
}

function parse_provider_value(val, pkey,   saveS, saveP, saveN, key, c, start, obj, name, typ, cnt, okcnt, delay, qid) {
  saveS = S; saveP = P; saveN = N
  cnt = 0; okcnt = 0
  S = val; N = length(S); P = 1
  skip_ws()
  if (substr(S, P, 1) != "{") { S = saveS; P = saveP; N = saveN; return }
  P++
  while (P <= N) {
    skip_ws(); c = substr(S, P, 1)
    if (c == "}") break
    if (c != "\"") break
    key = pstr(); skip_ws()
    if (substr(S, P, 1) != ":") break
    P++; skip_ws()
    if (key == "proxies" && substr(S, P, 1) == "[") {
      P++
      while (P <= N) {
        skip_ws(); c = substr(S, P, 1)
        if (c == "]") { P++; break }
        start = P; skip_value(); obj = substr(S, start, P - start)
        name = get_str(obj, "name"); typ = get_str(obj, "type")
        if (is_node(typ)) {
          cnt++
          delay = get_delay(obj)
          if (get_bool(obj, "alive") == "true") okcnt++
        }
        key = pkey SUBSEP name; qid = pkey ":" name
        if (name != "" && is_node(typ) && !(key in NODE_ENTRY)) {
          NODE_COUNT++; NODE_KEYS[NODE_COUNT] = key; NODE_ENTRY[key] = obj
          NODE_RAW_NAME[key] = name; NODE_PROVIDER_ID[key] = pkey; NODE_QUALIFIED[key] = qid
          NODE_KEY_BY_ID[qid] = key
          # /proxies exposes provider nodes by their real (prefixed) name only.
          # Map that wire name to the provider-qualified identity, and mark it
          # ambiguous instead of silently resolving to whichever provider came
          # first if an old/hand-edited runtime produces colliding real names.
          ACTUAL_OWNER_COUNT[name]++
          if (ACTUAL_OWNER_COUNT[name] == 1) ACTUAL_OWNER_ID[name] = qid
          else ACTUAL_OWNER_ID[name] = ""
        }
        skip_ws(); c = substr(S, P, 1)
        if (c == ",") { P++; continue }
        if (c == "]") { P++; break }
        break
      }
    } else skip_value()
    skip_ws(); c = substr(S, P, 1)
    if (c == ",") { P++; continue }
    if (c == "}") break
    break
  }
  PROVIDER_ORDER_COUNT++
  PROVIDER_NAMES[PROVIDER_ORDER_COUNT] = pkey
  PROVIDER_COUNT[pkey] = cnt
  PROVIDER_ALIVE[pkey] = okcnt
  S = saveS; P = saveP; N = saveN
}

function get_str(obj, key,   pat, t, out, c, i, e, hex4, cp) {
  pat = "\"" key "\"[ \t\r\n]*:[ \t\r\n]*\""
  if (!match(obj, pat)) return ""
  t = substr(obj, RSTART + RLENGTH); out = ""; i = 1
  while (i <= length(t)) {
    c = substr(t, i, 1)
    if (c == "\"") return out
    if (c == "\\") {
      e = substr(t, i + 1, 1)
      if (e == "n") { out = out "\n"; i += 2 }
      else if (e == "r") { out = out "\r"; i += 2 }
      else if (e == "t") { out = out "\t"; i += 2 }
      else if (e == "b") { out = out "\b"; i += 2 }
      else if (e == "f") { out = out "\f"; i += 2 }
      else if (e == "u") {
        hex4 = substr(t, i + 2, 4)
        cp = hexval4(hex4)
        if (cp >= 0 && cp <= 127) out = out sprintf("%c", cp)
        else out = out "\\u" hex4
        i += 6
      } else { out = out e; i += 2 }
    }
    else { out = out c; i++ }
  }
  return ""
}

function hexval4(h,   i, c, v, d) {
  if (length(h) != 4) return -1
  v = 0
  for (i = 1; i <= 4; i++) {
    c = tolower(substr(h, i, 1))
    d = index("0123456789abcdef", c) - 1
    if (d < 0) return -1
    v = v * 16 + d
  }
  return v
}

function get_bool(obj, key) {
  if (match(obj, "\"" key "\"[ \t\r\n]*:[ \t\r\n]*true([^A-Za-z]|$)")) return "true"
  return "false"
}

function get_delay(obj,   t, seg, val) {
  t = obj; val = -1
  while (match(t, /"delay"[ \t\r\n]*:[ \t\r\n]*[0-9]+/)) {
    seg = substr(t, RSTART, RLENGTH)
    sub(/^.*:/, "", seg)
    val = seg + 0
    t = substr(t, RSTART + RLENGTH)
  }
  return val
}

function is_group(t) {
  return t == "Selector" || t == "URLTest" || t == "Fallback" || t == "LoadBalance" || t == "Relay" || t == "Smart"
}
function is_builtin(t) {
  return t == "Direct" || t == "Reject" || t == "RejectDrop" || t == "Compatible" || t == "Pass" || t == "PassRule" || t == "Dns"
}
function is_node(t) { return t != "" && !is_group(t) && !is_builtin(t) }

function resolve(name, depth,   obj, typ, now) {
  if (depth > 12) return name
  obj = ENTRY[name]
  if (obj == "") return name
  typ = get_str(obj, "type")
  if (!is_group(typ)) return name
  now = get_str(obj, "now")
  if (now == "" || now == name) return name
  return resolve(now, depth + 1)
}

function route_json(group,   selected, ex, obj, typ, reg, delay, alive, qid, qkey) {
  if (group in ENTRY) selected = get_str(ENTRY[group], "now")
  else selected = ""
  ex = resolve(group, 0); qid = ""; obj = ""
  if ((ex in ACTUAL_OWNER_COUNT) && ACTUAL_OWNER_COUNT[ex] == 1) {
    qid = ACTUAL_OWNER_ID[ex]; qkey = NODE_KEY_BY_ID[qid]; obj = NODE_ENTRY[qkey]
  }
  typ = (obj == "") ? "" : get_str(obj, "type")
  reg = region_of(ex)
  delay = (obj == "") ? -1 : get_delay(obj)
  alive = (obj == "") ? ((ex == "DIRECT" || ex == "REJECT") ? "true" : "false") : get_bool(obj, "alive")
  return "{\"group\":\"" jesc(group) "\",\"selected\":\"" jesc(selected) "\",\"exit\":\"" jesc(ex) "\",\"exitId\":\"" jesc(qid) "\",\"type\":\"" jesc(typ) "\",\"region\":\"" jesc(reg) "\",\"delay\":" delay ",\"alive\":" alive ",\"hasHistory\":" ((delay >= 0) ? "true" : "false") "}"
}

function jesc(x,   out, n, i, c, k, escaped) {
  out = ""; n = length(x)
  for (i = 1; i <= n; i++) {
    c = substr(x, i, 1)
    if (c == "\\") out = out "\\\\"
    else if (c == "\"") out = out "\\\""
    else if (c == "\r") out = out "\\r"
    else if (c == "\n") out = out "\\n"
    else if (c == "\t") out = out "\\t"
    else {
      escaped = 0
      for (k = 1; k < 32; k++) {
        if (c == sprintf("%c", k)) { out = out sprintf("\\u%04x", k); escaped = 1; break }
      }
      if (!escaped && c == sprintf("%c", 127)) { out = out "\\u007f"; escaped = 1 }
      if (!escaped) out = out c
    }
  }
  return out
}

function region_of(name,   t) {
  if (name == "") return "未知"
  t = toupper(name)
  if (name ~ /香港/ || t ~ /(^|[^A-Z])(HK|HKG)([^A-Z]|$)/) return "香港"
  if (name ~ /澳门/ || t ~ /(^|[^A-Z])(MO|MACAU|MFM)([^A-Z]|$)/) return "澳门"
  if (name ~ /台湾|台北/ || t ~ /(^|[^A-Z])(TW|TWN|TAIWAN)([^A-Z]|$)/) return "台湾"
  if (name ~ /日本|东京|大阪/ || t ~ /(^|[^A-Z])(JP|JPN|JAPAN)([^A-Z]|$)/) return "日本"
  if (name ~ /新加坡|狮城/ || t ~ /(^|[^A-Z])(SG|SGP|SINGAPORE)([^A-Z]|$)/) return "新加坡"
  if (name ~ /韩国|首尔/ || t ~ /(^|[^A-Z])(KR|KOR|KOREA)([^A-Z]|$)/) return "韩国"
  if (name ~ /美国|洛杉矶|圣何塞|纽约|西雅图|硅谷/ || t ~ /(^|[^A-Z])(US|USA|UNITED STATES)([^A-Z]|$)/) return "美国"
  if (name ~ /英国|伦敦/ || t ~ /(^|[^A-Z])(UK|GBR|GB|UNITED KINGDOM)([^A-Z]|$)/) return "英国"
  if (name ~ /德国|法兰克福/ || t ~ /(^|[^A-Z])(DE|DEU|GERMANY)([^A-Z]|$)/) return "德国"
  if (name ~ /荷兰|阿姆斯特丹/ || t ~ /(^|[^A-Z])(NL|NLD|NETHERLANDS)([^A-Z]|$)/) return "荷兰"
  if (name ~ /加拿大|多伦多|温哥华/ || t ~ /(^|[^A-Z])(CA|CAN|CANADA)([^A-Z]|$)/) return "加拿大"
  if (name ~ /法国|巴黎/ || t ~ /(^|[^A-Z])(FR|FRA|FRANCE)([^A-Z]|$)/) return "法国"
  if (name ~ /澳大利亚|澳洲|悉尼/ || t ~ /(^|[^A-Z])(AU|AUS|AUSTRALIA)([^A-Z]|$)/) return "澳大利亚"
  if (name ~ /新西兰/ || t ~ /(^|[^A-Z])(NZ|NZL)([^A-Z]|$)/) return "新西兰"
  if (name ~ /印度尼西亚|印尼/ || t ~ /(^|[^A-Z])(ID|IDN|INDONESIA)([^A-Z]|$)/) return "印度尼西亚"
  if (name ~ /印度/ || t ~ /(^|[^A-Z])(IN|IND|INDIA)([^A-Z]|$)/) return "印度"
  if (name ~ /马来西亚/ || t ~ /(^|[^A-Z])(MY|MYS|MALAYSIA)([^A-Z]|$)/) return "马来西亚"
  if (name ~ /泰国/ || t ~ /(^|[^A-Z])(TH|THA|THAILAND)([^A-Z]|$)/) return "泰国"
  if (name ~ /越南/ || t ~ /(^|[^A-Z])(VN|VNM|VIETNAM)([^A-Z]|$)/) return "越南"
  if (name ~ /土耳其/ || t ~ /(^|[^A-Z])(TR|TUR|TURKEY)([^A-Z]|$)/) return "土耳其"
  if (name ~ /俄罗斯/ || t ~ /(^|[^A-Z])(RU|RUS|RUSSIA)([^A-Z]|$)/) return "俄罗斯"
  if (name ~ /尼日利亚/ || t ~ /(^|[^A-Z])(NG|NGA|NIGERIA)([^A-Z]|$)/) return "尼日利亚"
  if (t == "DIRECT") return "直连"
  if (t == "REJECT" || t == "REJECT-DROP") return "拦截"
  return "其他"
}
