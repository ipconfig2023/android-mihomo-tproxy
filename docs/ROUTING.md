# 分流与容错说明

这份方案是**两层分流**：先在 iptables 决定“哪些 App 有资格进入代理”，再在 mihomo 内决定“进入代理的 App 的哪些请求直连、哪些走节点”。国内 App 在第一层就绕过了代理内核。

## 第一层：应用白名单（默认拒绝）

推荐并已实测的配置是 `state.conf`：

```ini
ENABLED=1
ACTIVE_PROFILE=main
PROXY_MODE=rule
APP_MODE=whitelist
WIFI_AUTO_SLEEP=0
RESTORE_ON_BOOT=1
BYPASS_VPN_APPS=1
```

`module/lib.sh` 在 `APP_MODE=whitelist` 时按下面的方式生成 iptables 规则：

1. 读取 `/data/adb/tproxy_meta/whitelist.conf` 里的包名，从 `/data/system/packages.list` 解析出 UID。
2. `mangle OUTPUT → TPMETA_OUT`：
   - gid `23333`（mihomo 自身）先清除 fwmark 并 RETURN；
   - uid `0-1999`（Android 核心/系统服务）豁免；
   - 识别到的 VPN 类 UID 豁免；
   - 目的地址是私网、回环、CGNAT、组播、广播等的流量豁免；
   - 仅对**白名单 UID** 的 TCP/UDP 执行 `MARK --set-xmark 0x200000/0x200000`；
   - 其它 App 的包直接离开链，不被打标。
3. `ip rule pref 9000 fwmark 0x200000/0x200000 lookup 100` → `table 100: local default dev lo`。
4. `mangle PREROUTING → TPMETA_PRE`：带 `0x200000` 标记的 TCP/UDP 用 `TPROXY --on-port 7893 --on-ip 127.0.0.1` 交给 mihomo。
5. `nat OUTPUT → TPMETA_DNS`：只对白名单 UID 发往 53 端口的 UDP/TCP 做 `REDIRECT --to-ports 1053`。

结果：**没有列入白名单的 App 既不进入 TPROXY，也不经过 mihomo DNS**。它们直接使用真实 Wi-Fi/蜂窝网络和真实出口 IP，不依赖 mihomo 的规则是否命中直连。新安装的 App 默认直连。

白名单之外还包含 `APP_MODE=blacklist` 与 `APP_MODE=all`：

- `blacklist`：列表内 App 绕过，其它全部进入代理内核；
- `all`：所有普通 App 进入代理内核，仅系统/VPN 类 UID 豁免；
- 生产使用推荐 `whitelist`，保证国内 App 默认不代理。

### 白名单选哪些 App

只放确实需要访问境外的 App，例如：Chrome/Edge 等浏览器、Telegram/Discord/X/Facebook/Instagram 等境外通讯社交、ChatGPT/Grok 等海外 AI、海外券商与加密 App、海外 eSIM、以及已安装的 Google 组件（`com.google.*`、`com.android.vending` 等）。

把常用国内 App 留在白名单外：微信、支付宝、淘宝/京东/拼多多、美团、滴滴、抖音/快手、B站、知乎、小红书、国内银行、政务、运营商、系统工具等。即便这些 App 内部访问了境外 CDN 或广告接口，因为 socket UID 不在白名单，仍然从真实网络发出。

> 注意：白名单文件本身会暴露你安装了哪些 App，属于设备隐私。本仓库只保存示例，不带真实清单；`.gitignore` 已忽略实际的 `whitelist.conf`。

### 运维命令

```sh
# 查看当前模式
sh /data/adb/modules/tproxy_meta/action.sh

# 查看白名单
sh /data/adb/modules/tproxy_meta/ctl.sh get-packages whitelist

# 临时新增一个需要代理的境外 App，然后重载
echo com.example.foreignapp >> /data/adb/tproxy_meta/whitelist.conf
sh /data/adb/modules/tproxy_meta/ctl.sh reload >/dev/null
```

## 第二层：mihomo 规则分流（只作用于白名单 App）

白名单 App 进入 mihomo 后，`mode: rule` 按规则表匹配：

- 私网/本地/回环、`GEOSITE,private`、`GEOSITE,cn`、`GEOIP,CN` 等 → `DIRECT`；
- 细分服务组（微软、苹果、游戏、AI、Telegram 等）→ 各自 `select` 组当前选中的出口；
- 最终 `MATCH` → `🐟 漏网之鱼` → `🔰 节点选择`。

如果使用机场完整规则，可将机场规则表合并进模板的 `rules`；本仓库模板给的是精简通用规则。规则只影响已经进入 mihomo 的白名单 App，不会改变国内 App 在第一层的绕行结果。

## 第三层：DNS

- 白名单 App 的 53 端口请求被重定向到 mihomo `redir-host` DNS（`127.0.0.1:1053`）。`geosite:cn,private` 走国内 DNS 直连；其它域名经代理侧 DoH 解析，避免污染。
- 非白名单 App 的 DNS 不在重定向范围内，走系统/路由器原生解析。
- `lib.sh` 的 `apply_private_dns()` 在第一次修改前把 `private_dns_mode` 和 `private_dns_specifier` 原值保存到数据目录（`private_dns_mode.orig`、`private_dns_specifier.orig`、`private_dns.backup`，均为 600）。随后只把 mode 改成 `off`，关闭 opportunistic DoT，避免它绕过 53 端口劫持；原 specifier 不改动。
- `restore_private_dns()` 在代理停止（`ctl stop`、关掉 ENABLED、应急 disable、Wi-Fi 自动休眠）、卸载（`uninstall.sh`）以及任何启动/规则失败回滚时恢复原值：普通值用 `settings put`，原值为 `null`（未设置）时用 `settings delete`。恢复成功后删除备份；恢复失败则保留备份并在后续 reconcile/卸载时重试。
- 如果读取原值失败，`apply_private_dns()` 拒绝修改并放弃启动。该机制不会把其它 App 标记为代理，只负责 DNS 防泄漏与可逆性。
- mihomo 自身以 gid `23333` 运行并被 iptables 整组豁免；它访问节点、DoH、订阅链接的流量不会回环到 TPROXY。

## IPv6 策略：对外 IPv6 阻断，不代理

当前实现是 **IPv4-only 代理 + 对需要代理的 App 阻断外部 IPv6**，不是 IPv6 代理：

- mihomo 配置强制 `ipv6: false`、`dns.ipv6: false`；固定端口检查也强制这两项。
- `ip6tables filter OUTPUT → TPMETA_OUT6` 对回环、link-local、ULA (`fc00::/7`)、组播、mihomo gid `23333`、系统 uid 0-1999、VPN 类 UID 放行；对白名单 App（或 all/blacklist 模式下进入代理的 App）发往外部 IPv6 的流量执行 `REJECT --reject-with icmp6-adm-prohibited`，让 Happy Eyeballs 快速回落到 IPv4 的 TPROXY 路径。
- 非白名单 App（包括所有国内 App）不在此 IPv6 阻断范围内，它们的 IPv6 直连行为不变。
- 如果网络本身没有可用 IPv6 路由，则 IPv6 请求自然失败并回落 IPv4；这与上述规则叠加，效果一致。
- 本方案不提供 IPv6 节点出网，也不会把 IPv6 流量伪装成 IPv4 代理。状态 JSON 的 `ipv6Policy` 固定报告 `block-external-for-proxied-apps`，`action.sh` 也直接显示该策略。

## 热点 / 网络共享限制

当前 TPROXY 规则只挂在 `mangle OUTPUT`（本机进程发出的包）；`PREROUTING` 只接收本机打标后经 `lo` 回环的包。**没有**为 `FORWARD` 或热点接口的转发流量添加 TPROXY/策略路由，因此：

- 本机 App 的代理与白名单机制按文档生效；
- 手机开启热点后，连接热点的其它设备流量不会被本方案代理，也不受白名单约束，它们按系统热点/NAT 的原始路径出网；
- 如果以后需要代理热点客户端，必须另行增加 `PREROUTING/FORWARD` 规则、接口识别与回程路由（属于独立功能，当前版本未实现，也不声称支持）。

状态 JSON 的 `hotspotClients` 字段为 `unsupported-output-only`，表示这是已知限制而不是已支持能力。

## 订阅节点池与自动选择

`proxy-providers` 可配置多个机场订阅。每个 provider：

- `type: http`、`interval: 86400`：每天重新拉取节点；
- `proxy: DIRECT`：拉订阅本身直连，避免依赖尚未选出的代理节点；
- `path: ./<name>_provider.yaml`：缓存到 profile 的 workdir；
- `header.User-Agent: clash.meta/1.19.35`：让机场返回 Clash YAML；
- `health-check`：原始 Provider 每 300 秒测 `https://www.gstatic.com/generate_204`；稳定/AI 关键词副本不另设健康检查。原始 Provider 的测速结果是原生 url-test/fallback 的依据。
- `exclude-filter`：剔除「剩余流量 / 到期 / 重置 / 海外用户 / 纯IPV6」等伪节点。

本机实测同时接入两个订阅：一个提供 16 个有效节点，另一个原始 43 条剔除 2 条提示后提供 41 个，共 57 个节点。所有组的 `use` 同时引用两个 provider；节点改名、增删后分组无需修改。

### 为什么主选择指向 `♻️ 自动选择`

`select` 类型是手动固定的：如果 `🔰 节点选择` 手工固定到某个节点，该节点挂了之后它会一直停在那里。把它改成：

```text
🔰 节点选择 = ♻️ 自动选择
```

模板不依赖任何作者当前订阅的完整节点名称，也不使用 group 级 `filter` 来构造可能为空的子组。mihomo v1.19.35 的实际行为是：`url-test/fallback` 组过滤结果为空时会合成名为 `COMPATIBLE` 的占位代理，外层 fallback 会误判它可用，从而绕过真正的主池兜底。最终方案是在 provider 层过滤并复制出节点视图：

```text
# 原始主 provider：不设 filter，始终保底
ovo / mj  use by main fallback

# 通用稳定关键词 provider 副本（同订阅 URL，独立缓存路径）
ovo_stable / mj_stable
  filter=(?i)(优化|GPT|Reality|专线|Vless|Vmess|Trojan|Shadowsocks|WireGuard)

# 通用 AI 地区+关键词 provider 副本
ovo_ai / mj_ai  见下节

# 主自动组：过滤副本优先，原始主池永远最后兜底
⚡ 低延迟自动  type=url-test  use=[ovo, mj]  tolerance=80
♻️ 稳定回退    type=fallback  use=[ovo_stable, mj_stable, ovo, mj]
  url=https://www.google.com/generate_204  interval=600  lazy=false
```

所有 provider 仍 `interval: 86400`、`proxy: DIRECT`，默认剔除伪节点；副本共享同一订阅 URL 但路径独立，因此每个机场每天会多拉取两次订阅（稳定副本与 AI 副本各一次）。真机发现 Hysteria2/QUIC 节点可能 `alive=true delay=73ms` 但无下行，因此稳定副本只贡献带稳定关键词的节点；若换机场后名称完全不同，副本过滤结果为0个节点，但主组仍包含原始 `ovo/mj` 的全部节点，fallback 自动使用它们。WSL 官方 mihomo v1.19.35 实测：正常过滤时主组选中 `日本-优化`（来自稳定副本），AI 组选中 UK Reality 节点，ChatGPT HTTP 200/OpenAI API 401；把所有副本 filter 改成不存在名称后，四个副本 provider 均为0，主组与 AI 组仍各有57个原始候选，选中原始池节点且 `all` 中无 `COMPATIBLE`。未选用的 `🚥 故障转移` interval 300 秒、`🎛 负载均衡` interval 900 秒，均 `lazy: true`。主选择持久化的是“自动选择组”这个名字，因此：

- 正常时按 `use` 顺序优先尝试稳定副本中的存活节点；
- 某节点失效后 fallback 在同一顺序列表中继续尝试其它节点；
- 过滤副本为空、全部失效或某个机场不可用时，仍会落到原始 `ovo/mj` 主节点池。

`tests/test_tooling.py` 用与作者订阅不同的虚构名称（东京-优化、US-Seattle-Reality、伦敦-Vless、GPT-新加坡等）验证宽泛匹配，并用 RandomNode/香港HK-HY2/新加坡SG-HY2/AnyTLS-Unknown 验证不匹配；同时校验主 provider 无 filter、副本 URL 继承输入、fallback `use` 顺序以原始主池结尾、单 provider 模式移除所有 `mj*` 副本及组引用无环。完整模板通过官方 mihomo v1.19.35 `-t` 与实际启动/API 校验。

### ChatGPT / OpenAI 为什么要绕过香港节点

OpenAI 不支持香港地区，访问 `chatgpt.com`、`api.openai.com` 等域名时可能直接返回地区不可用或拒绝服务。主自动组按延迟选择，而香港节点往往最快，因此不能让 `🤖 人工智能` 继续继承 `🔰 节点选择`。

`🤖 人工智能` 同样使用 provider 副本，不写死任何完整节点名，也不使用可能产生 `COMPATIBLE` 的空组过滤：

```text
ovo_ai / mj_ai  provider 级 filter（同一个 URL，各自独立 path）
  filter=(?i)((支持地区词).*(稳定关键词)|(稳定关键词).*(支持地区词))

🤖 人工智能  type=fallback  use=[ovo_ai, mj_ai, ovo, mj]
  url=https://www.google.com/generate_204  interval=600  lazy=false
```

支持地区词包括新加坡/狮城、日本/东京/大阪、台湾/台北、美国/洛杉矶/圣何塞/纽约/西雅图、英国/伦敦、德国/法兰克福、荷兰/阿姆斯特丹、加拿大/多伦多/温哥华、法国/巴黎、韩国/首尔、澳洲/澳大利亚/悉尼、新西兰、印度、印尼、马来西亚、泰国、越南，以及 SG/JP/TW/US/UK/GB/DE/NL/CA/FR/KR/AU/NZ/IN/ID/MY/TH/VN；稳定关键词与主稳定副本一致。地区词与关键词顺序都接受（`新加坡-优化-GPT` 与 `GPT-新加坡` 均可匹配），香港/HK 不在地区列表中，HY2/AnyTLS 因不含稳定关键词也不在 AI 副本候选中（原始主池作为最后兜底时仍可能包含它们，这是明确的可达性优先降级）。WSL 实际运行 AI 副本贡献33个候选，`ovo_stable` 首次拉取曾 TLS 超时但 `mj_stable/mj_ai/ovo_ai` 正常，fallback 仍选中 UK Reality 并成功访问 ChatGPT/OpenAI。若所有 AI 副本为空或全部失效，后两项原始 `ovo/mj` 自动接管，等价于主组全量兜底；不会出现空组或直连 `COMPATIBLE`。此前固定节点真机版本已实测 ChatGPT 200/OpenAI401；通用副本版本已在 WSL 官方同版本实测 200/401，手机当前离线，待重连部署后再做真机复测。

### 控制器 UI 的三种模式

| UI 选择 | state.conf | 流量行为 |
|---|---|---|
| 关闭代理 | `ENABLED=0` | `ctl.sh mode off` 停止 daemon 的代理状态、撤掉规则、恢复原 Private DNS，所有 App 直连 |
| 分应用代理 | `ENABLED=1`, `APP_MODE=whitelist`, `PROXY_MODE=rule` | 仅白名单 UID 打 mark 进入 mihomo，未勾选 App 绕过；规则内国内 DIRECT、国外走自动选择 |
| 全局代理 | `ENABLED=1`, `APP_MODE=all`, `PROXY_MODE=global` | 所有普通 App 进入 mihomo 的 global 模式；启动时先将内置 `GLOBAL` 选择器绑定到 `🔰 节点选择`（其指向自动选择组），避免 global 模式落到未预期的任意节点 |

白名单由 UI 直接写入 `whitelist.conf`，调用 `ctl.sh ui-set-whitelist` 后立即重算规则；`ctl.sh ui-status` 为界面提供不含 Secret、无需 PackageManager 扫描的快速状态。所有模式操作仍经过 `op.lock` 与原有 reconcile/回滚逻辑。

控制器自身的网络流量必须绕过 TPROXY，否则全局模式下会把控制请求再次送进代理。`APP_PKGS` 默认为 `dev.tproxy.controller io.github.igngserver.tproxymeta`（可用 `TPROXY_APP_PKGS` 覆盖），`resolve_app_uids()` 逐个包查询 UID、忽略未安装包并去重；`OWN_UIDS` 参与规则哈希，并在 IPv4 mangle、DNS nat 重定向、IPv6 filter 三张表里逐个加入 `-m owner --uid-owner UID -j RETURN`。新控制器 UID 与旧上游包 UID 都受豁免，包名变更后新增或删除列表项会改变规则哈希并触发规则重装。

### 动态机场订阅管理（v2.4.1）

- 注册表 `/data/adb/tproxy_meta/airports.tsv`（mode 600）每行 `id<TAB>显示名称<TAB>https URL`；UI 只读取 `id/name`，订阅 URL 不返回界面、不出日志。首次使用时从现有 runtime 的 `ovo/mj` 原始 provider 自动迁移。
- `ctl.sh airports-list` 返回 `{"airports":[{"id":"ovo","name":"..."}]}`；`airport-add` 从 stdin 读取名称和 URL，经 `module/urlvalidate.awk`（与 `scripts/render-config.py` 同一严格 ASCII/hostname/IPv4/IPv6/port/userinfo/control/format/placeholder 规则）校验后分配 `air1` 等安全 ID，追加注册表并重建 runtime；`airport-delete <id>` 至少保留一个机场，成功后删除该 ID 的三份 provider 缓存；`airport-refresh <id>` 通过认证 API 依次 PUT 刷新 `<id>`、`<id>_stable`、`<id>_ai`，每项最多尝试 3 次，返回 `original/stable/ai` 三个独立 `{ok,attempts}` 与 `ok/id/refreshed/total/full`。UI 明确显示「全部成功 · 原始… 稳定… AI…」「部分成功 · …」或「全部失败」；`ok` 只由原始 provider 决定。
- `module/runtime.awk` 根据 `airports.tsv` 与 `module/runtime.static.yaml` 生成 runtime：每个机场产生原始 provider（含健康检查）、`_stable` 关键词副本、`_ai` 地区副本；自动组 `use` 为所有 `_stable` 按注册顺序后接所有原始 provider，AI 组为所有 `_ai` 后接所有原始 provider；其它选择组使用全部原始 provider。空注册表/渲染失败不会替换旧文件。
- 新 runtime 先做设备语义校验与 `mihomo -t`，再原子替换 registry/runtime 并 `reconcile 1`；替换前备份当前 registry/runtime，内核启动失败时恢复两份备份并尝试重启旧配置。首次成功提交前保留 `runtime.pre-airports.bak`（mode 600），它是跨正常操作的持久回滚基线，不参与瞬态清理；模块卸载时由 `cleanup_uninstall_airport_state` 删除备份、注册表、缓存临时文件和 auth/API 残留。
- `runtime.awk` 仅接收 `-v secret_file=<路径>` 并从 mode 600 文件读取单行 32 hex Secret，不接受 Secret 值参数。`lib.sh` 的统一 `tproxy_temp_register/cleanup` + EXIT/HUP/INT/TERM trap 管理认证配置、API/nodes 响应、runtime 临时文件和 rollback 文件；成功/失败/信号/磁盘写入失败后均删除瞬态，Host 用 `/proc/<pid>/cmdline` 验证无 Secret 字节。
- 控制器纯白底正蓝主题（v1.3.5 页头仅文字、不显示应用内图标）：主页面/弹窗/列表页面背景与卡片/输入框均为纯白 `#FFFFFF`、主色 `#1D4ED8`/`#2563EB`、主文字 `#12213A`、选中态 `#E8F1FF`、警告橙色、危险红色；状态栏/导航栏白底深色图标。

### 控制器手动选择主节点（v2.5.0）

- 控制器 `ui-select-node` 不带节点参数，节点名从 stdin 读取（限 256 字符，拒绝空值/换行），经 `json_escape` 构造 JSON body。
- `ctl.sh` 获取操作锁并确认 mihomo 运行后，只向固定 UTF-8 编码路径 `/proxies/%F0%9F%94%B0%20%E8%8A%82%E7%82%B9%E9%80%89%E6%8B%A9` 发送 `PUT {"name":"<节点>"}`；成功后再 `DELETE /connections`，让已有 TCP/UDP 会话重连到新出口。
- 该 API 只接受主选择组中真实存在的节点或 `♻️ 自动选择` 组名；仅返回白名单状态 JSON，不泄漏原始 `/proxies` 响应或 Secret。Host 回归验证 stdin、固定路径、JSON body、恢复自动选择入口与旧连接清理。

## v2.6.0 原生双自动策略

- `♻️ 稳定回退`：mihomo 原生 `fallback`，按候选顺序选第一个可用节点，当前可用时保持；用于优先级容灾，不按全体延迟排序。
- `⚡ 低延迟自动`：mihomo 原生 `url-test`，候选只来自原始未过滤 Provider，Provider 层 health-check 每 300 秒；`tolerance:80` 防止几毫秒抖动切换，`interval:300`、`timeout:5000`、`max-failed-times:3`、`lazy:false`。
- `🛡 故障转移`：独立原生 fallback；`🔒 手动锁定`：点击真实节点设置为 `🔰 节点选择` 当前项，直到用户切换策略或节点。
- 不实现自定义加权评分，不引入 `smart/uselightgbm` 等未确认字段；关键词副本只用于候选池筛选，不作为质量证明。UI 只显示内核返回的最近测速延迟/可用状态。
- Host/Python 测试覆盖 fallback 顺序选择、url-test 选择较低延迟、tolerance 边界不切换、失败候选不保留，以及配置中原始 Provider 健康检查与组参数。

### 手动刷新订阅

```sh
# 刷新全部已配置 provider（默认 ovo mj）
su -c 'sh /data/adb/tproxy_meta/refresh_sub.sh'

# 只刷新其中一个
su -c 'sh /data/adb/tproxy_meta/refresh_sub.sh ovo'
su -c 'sh /data/adb/tproxy_meta/refresh_sub.sh mj'
```

若某次刷新失败（例如机场临时返回 503），mihomo 会保留该 provider 上一次缓存的节点列表，其它 provider 不受影响；后续周期会再尝试。

## 配置生成、语义校验与热切换

- `raw.yaml` 是用户/订阅层的源配置，不被运行脚本改写。`runtime.yaml` 接受由 `render-config.py` 在 profile 提交阶段生成的独立运行配置：生成文件首行带 provenance 标记 `# tproxy-runtime: generated-by-render-config-v1`，设备端校验器缺少该标记就拒绝启动/提交。手写或第三方的复杂 YAML 不会被当作受支持的 runtime；Python 渲染阶段已用 PyYAML 完整解析/序列化，设备端 AWK 校验只是针对固定字段的 fail-closed 第二道防线。**该标记只是格式/来源约定，不是密码学签名或防篡改证明**：拥有 root 的攻击者可以改文件并伪造注释。真正的防篡改需要独立密钥签名和安全存储，本模块不声称提供该能力；运行时文件权限 600、root-only 数据目录与 Magisk 模块签名才是当前信任边界。
- `ctl.sh commit-profile` / `write-profile ... runtime` / `test-config` 都会调用 `validate_runtime_semantics`；`start_mihomo()` 启动前再用同一校验器检查，不通过就不会启动内核或修改 Private DNS。
- 强制约束至少包括：`mode: rule`、`tproxy-port: 7893`、`mixed-port: 7890`、`port/socks-port/redir-port: 0`、`allow-lan: false`、`bind-address: 127.0.0.1`、`ipv6: false`、`external-controller: 127.0.0.1:19093`、`tun.enable: false`、`dns.enable: true`、`dns.ipv6: false`、`dns.listen: 127.0.0.1:1053`，以及 `secret` 必须为 **恰好 32 位十六进制** 且与设备 `/data/adb/tproxy_meta/secret` 一致。校验失败返回非零并给出具体字段。`render-config.py --secret` 同样只接受 32 位十六进制；默认随机生成同格式值。
- `render-config.py` 用 `urllib.parse.urlsplit()` 严格校验 URL：scheme 仅 http/https；拒绝空/首尾空白、任意嵌入空白、控制/格式/代理字符、反斜杠；拒绝缺失/空主机、非法 DNS 标签（空标签、首尾连字符、下划线、非法 IP、全数字伪 IP）、空端口、非数字/越界/0 端口、authority 中的 userinfo 凭据。主机允许合法 IPv4/IPv6、ASCII DNS、IDNA 域名。错误只报告标签与原因，不回显含订阅 token 的 URL；畸形成功被拒绝后不产生 runtime/secret。
- `service.sh` 与 `lib.sh` 不再用 `sed -i` 修改任何 `raw.yaml`/`runtime.yaml`。`ctl.sh set PROXY_MODE rule|global|direct` 保存 `state.conf` 后，若 mihomo 存活则通过带 Bearer secret 的 loopback API `PATCH /configs {"mode":"..."}` 即时切换；API 失败则把内存状态回滚为原值并返回错误。下次启动时按 `state.conf` 的 `PROXY_MODE` 对内核应用，运行文件保持原样。

## 状态、密钥与日志

- `ctl.sh status` 的 JSON 不再包含 `secret` 字段；只报告 `apiSecretConfigured` 布尔值、端口、模式、接口、IPv6/热点策略等。状态文本用完整 JSON 字符串转义（反斜杠、引号、CR、LF、TAB 及控制字符），恶意 SSID/错误文本不会破坏 JSON。
- `ctl.sh` 不提供返回 API secret 的命令。受限 `ctl.sh api` 只支持 `version`、`close-connections`（DELETE，无 body）、`refresh <provider>`（PUT，无 body）。`version` 由 AWK 提取版本串并校验字符集/长度后重新生成只含 `version`、`meta` 的对象；其它成功响应无论 body 内容都丢弃。`rules/connections/configs/proxies/providers` 均拒绝且不触发 curl。响应不是过滤原始 JSON，而是字段白名单重建，因此 `client-id/client-secret` 等自定义字段或 `vless://` URI 没有输出机会。
- 所有 loopback API 认证由 `mihomo_curl_auth_config()` 写入 mode 600 的私有 `curl --config` 文件，curl argv 只有 `--config <path>`，不包含 Bearer Secret；`mihomo_api_request`、`mihomo_api_proxy` 返回前删除 config，`refresh_sub.sh` 用 `trap` 在退出/中断时删除。
- `read-profile`、`read-cmfa` 只返回 `{profile,kind|uuid,bytes,sha256}` 元数据，绝不返回原始 YAML；`get-profiles` 只枚举校验后的 profile 目录 ID；`save-profiles` 命令及任意 `index.json` 写入逻辑已删除，调用返回 usage 错误且不修改文件；`test-config` 只返回 `{"ok":bool,"exitCode":n}`，不转述 mihomo 错误文本。`commit-profile` 校验失败只给出通用错误，不打印原始配置或内核 stderr。`redact_config_output` 已删除，结构化输出不再依赖字段黑名单。
- `module/redact.awk` 仅承担自由文本日志的纵深脱敏：URL query 整体替换、Bearer/Basic 凭证、本地 API secret 字面值；整段清除 `vless://`、`vmess://`、`ss://`、`ssr://`、`trojan://`、`socks5://`、`hysteria2://`、`hy2://`、`tuic://`、`anytls://`、`wireguard://`/`wg://` 及任意带 userinfo 的 URI，并清除 JSON/YAML/query 形式的 `client-id/client-secret/private-key/pre-shared-key/auth-str/obfs-password/access-key/secret-key/api-key/session-token/credential/cookie` 等厂商认证字段。Secret 通过 `index()` 字面量替换。mihomo 的 stdout/stderr 经 FIFO 交给独立 awk 进程；daemon.log、last_error、`ctl logs` 共用该规则，旧日志下次启动先清洗。若 `BUSYBOX` 不存在/不可执行或 `redact.awk` 不可读，`redact_stream` 不输出任何原始文本、返回非零并向 stderr 报 `refusing output`；旧的不完整 sed 降级规则已完全移除，`ctl logs`/`redact_text`/`sanitize_log_file` 都不能绕过该 fail-closed 行为。
- 日志器是外部进程启动并显式关闭锁 fd，防止后台 shell 函数继承 `op.lock`/`daemon.lock` 导致 ctl/卸载卡死。启动 mihomo 前先等待 redactor 健康检查通过（进程存活且 `/proc/PID/cmdline` 含本模块的 `redact.awk` 路径并经过短暂稳定期）；redactor 启动失败时立即中止，避免 mihomo 阻塞在 FIFO 打开上。mihomo 监听端口就绪后还会再次确认 redactor 存活，若期间退出则回滚启动。停止时同样先校验 cmdline 归属，绝不根据 PID 文件里的裸数字 kill 可能复用的无关 PID。PID 归属检查先读取 `/proc/PID/stat`，僵尸/死亡状态直接拒绝，避免在部分 Android 内核上读取僵尸 cmdline 阻塞（真机回归曾触发并已修复）。

## 启动、回滚与卸载

- `start_mihomo` 启动前做 preflight：必需二进制/工具、`redact.awk` 存在、state 模式合法、runtime 标记与语义校验通过、内核 iptables 有 TPROXY target。
- 任何启动失败、模式应用失败、规则安装/自检失败都会走同一个 `rollback_runtime()`：`teardown_rules`（含 IPv6 与 ip rule/table）→`stop_mihomo`→`restore_private_dns`→runtime.state=`error`。`install_rules` 自身失败也会先清理半成品规则再返回。
- `service.sh` 同时捕获 `EXIT/TERM/INT/HUP`，清理函数幂等；崩溃的 mihomo 进程由守护循环在下一次 reconcile 重新拉起，备份的 Private DNS 原值在恢复期间保留。
- `uninstall.sh` 调用统一的 `stop_daemon()`（校验 `/proc/PID/cmdline` 后 TERM、超时升级 KILL，不依赖未定义变量），再在操作锁保护下执行同一个 `cleanup_runtime_locked()`：撤销 TPROXY 规则、停止 mihomo、恢复 Private DNS。即使 daemon 被 KILL 或锁不可用也会执行幂等清理。
- UID 获取优先 `cmd package list packages -U`（解析每个包的主 UID，忽略 `,1010172` 多用户后缀），失败才回退 `/data/system/packages.list`；结果短期缓存，避免守护循环频繁调用 PackageManager。
- Wi-Fi SSID 的 `iw` 回退会遍历 `iw dev`/sysfs 中实际存在的无线接口，不硬编码 `wlan0`；活动接口同样由 `ip route get` 动态识别并在状态 JSON 输出接口名、IPv4、IPv6 地址。

## 设备端文件

| 路径 | 作用 | 敏感级别 |
|---|---|---|
| `/data/adb/tproxy_meta/profiles/main/runtime.yaml` | mihomo 运行配置，含订阅 URL、节点/规则、API secret | 高，600 |
| `/data/adb/tproxy_meta/secret` | 本机 API secret | 高，600 |
| `/data/adb/tproxy_meta/profiles/main/workdir/*_provider.yaml` | 订阅节点缓存，含节点凭据 | 高，600 |
| `/data/adb/tproxy_meta/whitelist.conf` | 应用白名单（安装 App 清单） | 隐私，600 |
| `/data/adb/tproxy_meta/state.conf` | 模式开关 | 低 |
| `/data/adb/tproxy_meta/run/mihomo.log` | 日志，可能含目标域名 | 中 |
| `/data/adb/tproxy_meta/private_dns_mode.orig` / `private_dns_specifier.orig` / `private_dns.backup` | Private DNS 原值与保管标记；恢复成功后删除 | 中，600 |


## v2.6.1 修正

- AI 空池安全：内层 `🧠 AI候选`（url-test + filter + empty-fallback: REJECT）只选择符合地区关键词的候选；外层 `🤖 人工智能`（fallback）优先使用内层，失败时回退 `⚡ 低延迟自动`，不再直接拒绝 AI 连接。
- 同身份：节点主键为 Provider ID + 节点名；输出 `id`、`provider`，同名节点分别显示 `[机场名] 节点名`，不再静默丢弃后续机场同名节点。真实 Mihomo 对同名 Provider 节点选择是否可区分仍需真机 API 验证。
- 可用性：删除用历史 delay 覆盖 alive 的逻辑，`alive` 与最近 delay 分别显示。
- 所有自动选择均为原生机制；未做真机 url-test 失效切换/tolerance 动态测试，构建仍为预发布。
