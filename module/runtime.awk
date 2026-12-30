# Generate a complete mihomo runtime from:
#   file 1: airports.tsv  (id <TAB> display name <TAB> subscription URL)
#   file 2: runtime.static.yaml layout with provider/group placeholder lines
#   -v secret_file=<path to the root-only mode-600 secret file>
# The API secret is read directly from that file inside AWK. It is never placed
# in -v assignments, environment variables, shell arguments or process argv.
# Only validated IDs/URLs from the root-only registry are emitted. Output is a
# newly built allowlisted runtime; no credentials are printed to stdout.
FNR == 1 { FILE_COUNT++ }
FILE_COUNT == 1 {
  n = split($0, f, "\t")
  if (n >= 3 && f[1] ~ /^[a-z][a-z0-9_]{0,23}$/ && f[3] ~ /^https:\/\//) {
    ID_COUNT++; IDS[ID_COUNT] = f[1]; URLS[f[1]] = f[3]
  }
  next
}
FILE_COUNT == 2 {
  if ($0 == "# __TPROXY_PROVIDERS__") { emit_providers(); next }
  if ($0 == "# __TPROXY_GROUPS__") { emit_groups(); next }
  if ($0 ~ /^secret:[ \t]*/) { print "secret: \"" SECRET "\""; next }
  print
}
END { if (ID_COUNT == 0) exit 1 }

function esc(x) {
  gsub(/\\/, "\\\\", x)
  gsub(/"/, "\\\"", x)
  return x
}

function emit_providers(   i, id, url) {
  for (i = 1; i <= ID_COUNT; i++) {
    id = IDS[i]; url = URLS[id]
    emit_provider(id, url, id, 1, "")
  }
}

function emit_provider(key, url, pathbase, health, filter) {
  print "  " key ":"
  print "    type: http"
  print "    url: \"" esc(url) "\""
  print "    interval: 86400"
  print "    path: ./" pathbase "_provider.yaml"
  print "    proxy: DIRECT"
  print "    header:"
  print "      User-Agent:"
  print "      - \"clash.meta/1.19.35\""
  if (health) {
    print "    health-check:"
    print "      enable: true"
    print "      url: https://www.gstatic.com/generate_204"
    print "      interval: 300"
  }
  print "    exclude-filter: \"剩余|到期|重置|海外用户|纯IPV6\""
  if (filter != "") print "    filter: \"" esc(filter) "\""
}

function emit_originals(indent) {
  for (i = 1; i <= ID_COUNT; i++) print indent IDS[i]
}

function emit_groups(   i) {
  print "- name: \"🔰 节点选择\""
  print "  type: select"
  print "  proxies: [\"⚡ 低延迟自动\", \"♻️ 稳定回退\", \"🚥 故障转移\", \"🎯 全球直连\", \"🎛 负载均衡\"]"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"⚡ 低延迟自动\""
  print "  type: url-test"
  print "  url: https://www.gstatic.com/generate_204"
  print "  interval: 300"
  print "  tolerance: 80"
  print "  timeout: 5000"
  print "  max-failed-times: 3"
  print "  lazy: false"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"♻️ 稳定回退\""
  print "  type: fallback"
  print "  url: https://www.gstatic.com/generate_204"
  print "  interval: 300"
  print "  timeout: 5000"
  print "  max-failed-times: 3"
  print "  lazy: false"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"🎯 全球直连\""
  print "  type: select"
  print "  proxies: [DIRECT]"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"🚥 故障转移\""
  print "  type: fallback"
  print "  url: https://www.gstatic.com/generate_204"
  print "  interval: 300"
  print "  timeout: 5000"
  print "  max-failed-times: 3"
  print "  lazy: true"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"🎛 负载均衡\""
  print "  type: load-balance"
  print "  url: https://www.gstatic.com/generate_204"
  print "  interval: 900"
  print "  lazy: true"
  print "  strategy: consistent-hashing"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"🧠 AI候选\""
  print "  type: url-test"
  print "  url: https://www.google.com/generate_204"
  print "  interval: 300"
  print "  tolerance: 80"
  print "  timeout: 5000"
  print "  max-failed-times: 3"
  print "  lazy: false"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"
  print "  filter: \"" esc(AI_FILTER) "\""
  print "  empty-fallback: REJECT"

  print "- name: \"🤖 人工智能\""
  print "  type: fallback"
  print "  url: https://www.google.com/generate_204"
  print "  interval: 300"
  print "  timeout: 5000"
  print "  max-failed-times: 3"
  print "  lazy: false"
  print "  proxies: [\"🧠 AI候选\", \"⚡ 低延迟自动\"]"

  print "- name: \"📲 电报消息\""
  print "  type: select"
  print "  proxies: [\"🔰 节点选择\", \"♻️ 稳定回退\", \"🎯 全球直连\"]"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"🎮 游戏平台\""
  print "  type: select"
  print "  proxies: [DIRECT, \"🔰 节点选择\", \"♻️ 稳定回退\"]"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"Ⓜ️ 微软服务\""
  print "  type: select"
  print "  proxies: [DIRECT, \"🔰 节点选择\", \"♻️ 稳定回退\"]"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"🍎 苹果服务\""
  print "  type: select"
  print "  proxies: [DIRECT, \"🔰 节点选择\", \"♻️ 稳定回退\"]"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"

  print "- name: \"🐟 漏网之鱼\""
  print "  type: select"
  print "  proxies: [\"🔰 节点选择\", \"♻️ 稳定回退\", \"🎯 全球直连\"]"
  print "  include-all-providers: true"
  print "  include-all-proxies: false"
}

BEGIN {
  if (secret_file == "") exit 20
  line = ""
  if ((getline line < secret_file) <= 0) { close(secret_file); exit 21 }
  extra = ""
  extra_rc = getline extra < secret_file
  close(secret_file)
  if (extra_rc > 0) exit 22
  if (line !~ /^[0-9A-Fa-f]{32}$/) exit 23
  SECRET = line
  STABLE_FILTER = "(?i)(优化|GPT|Reality|专线|Vless|Vmess|Trojan|Shadowsocks|WireGuard)"
  AI_FILTER = "(?i)((新加坡|狮城|日本|东京|大阪|台湾|台北|美国|洛杉矶|圣何塞|纽约|西雅图|英国|伦敦|德国|法兰克福|荷兰|阿姆斯特丹|加拿大|多伦多|温哥华|法国|巴黎|韩国|首尔|澳洲|澳大利亚|悉尼|新西兰|印度|印尼|马来西亚|泰国|越南|SG|JP|TW|US|UK|GB|DE|NL|CA|FR|KR|AU|NZ|IN|ID|MY|TH|VN).*(优化|GPT|Reality|专线|Vless|Vmess|Trojan|Shadowsocks|WireGuard)|(优化|GPT|Reality|专线|Vless|Vmess|Trojan|Shadowsocks|WireGuard).*(新加坡|狮城|日本|东京|大阪|台湾|台北|美国|洛杉矶|圣何塞|纽约|西雅图|英国|伦敦|德国|法兰克福|荷兰|阿姆斯特丹|加拿大|多伦多|温哥华|法国|巴黎|韩国|首尔|澳洲|澳大利亚|悉尼|新西兰|印度|印尼|马来西亚|泰国|越南|SG|JP|TW|US|UK|GB|DE|NL|CA|FR|KR|AU|NZ|IN|ID|MY|TH|VN))"
}
