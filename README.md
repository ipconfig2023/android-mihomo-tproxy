# Android Root TProxy：mihomo 透明代理（不占用 VPN 槽位）

在已 root 的 Android 手机上，以 Magisk 模块方式运行 mihomo，通过 `iptables` + `TPROXY` 接管代理流量：不创建 `VpnService`、不占用系统 VPN 槽位、不出现状态栏钥匙图标、不创建 tun 网卡。

**默认采用应用白名单制**：只有白名单里的境外 App 才进入 mihomo；国内 App 以及其它未列入白名单的 App 在 iptables 层直接绕过，完全不经过代理内核。订阅节点支持多个机场、每天自动更新，主选择默认指向原生 `url-test` 低延迟自动（80ms 容差），同时提供原生 `fallback` 稳定回退、故障转移与手动锁定入口。

> 本仓库不包含任何真实订阅链接、订阅 token、节点密码、API 密钥或设备上的实际应用白名单。真实凭据只应存在于手机的 `/data/adb/tproxy_meta/` 和本地被 `.gitignore` 忽略的 `build/`。

## 已验证环境

- 机型：Redmi K50 Ultra（`22081212C` / `diting`），Android 17（SDK 37），arm64-v8a
- Magisk 31.1（31100），SELinux Enforcing
- 内核：`iptables v1.8.11 (legacy)`，支持 `TPROXY` target 与策略路由
- mihomo：v1.19.35 `android arm64 with_gvisor`（支持 vmess / anytls / hysteria2 / vless / ss 等订阅节点）
- 模块基座：IGNGserver/tproxy-meta 2.0.0（GPLv3）
- 实测：Google `generate_204` 返回 204；YouTube、GitHub、百度返回 200；Chrome 对应 UID 的流量经自动选中的节点出网；`dumpsys connectivity` 只有 WIFI/CELLULAR，无 VPN 网络；重启后自动恢复。

其它机型需要内核支持 `TPROXY` 且使用 legacy iptables；不保证所有 Android 发行版通用。

## 工作方式

```text
App socket
  └─ iptables mangle OUTPUT → TPMETA_OUT
       ├─ 白名单外 App：不匹配任何 MARK 规则 → 真实 Wi-Fi/蜂窝网络直连
       │     国内 App 全部落在这里；DNS 也不重定向
       └─ 白名单 UID（TCP/UDP）：打 fwmark 0x200000
            └─ ip rule pref 9000 → table 100 → local default dev lo
                 └─ mangle PREROUTING TPROXY → 127.0.0.1:7893（mihomo）
                      └─ mihomo mode: rule
                           ├─ 国内/私网规则 → DIRECT（从真实网卡发出）
                           └─ 其余 → 🔰 节点选择 → ⚡ 低延迟自动（url-test）或 ♻️ 稳定回退（fallback）

白名单内 App 的 DNS：nat OUTPUT 重定向 53 → mihomo 127.0.0.1:1053（redir-host）
非白名单 App 的 DNS：不重定向，系统原生解析
Private DNS：修改前备份原 mode/specifier；运行期间设 off；停止/卸载/启动失败时恢复原值
IPv6：IPv4-only 代理；对需要代理的 App 阻断外部 IPv6 并回落 IPv4，不做 IPv6 代理
热点客户端：不代理（规则仅覆盖本机 OUTPUT，不处理 FORWARD/热点转发）
mihomo 自身：uid 0 / gid 23333，iptables 按 gid 豁免，节点/订阅/DoH 流量不回环
```

`tun.enable` 保持 `false`。详细的分层说明、iptables 规则、IPv6/热点限制、DNS 保管、配置校验、故障回滚与安全边界见 [docs/ROUTING.md](docs/ROUTING.md)。

## 目录结构

```text
.
├─ module/                       # Magisk 模块源文件（脚本 + module.prop + META-INF）
│  └─ redact.awk                 # 日志脱敏：URL query/token/Bearer/本地 API secret
├─ config/
│  ├─ runtime.example.yaml       # 双 provider + 自动选择 + 占位符配置模板
│  ├─ state.conf.example         # 默认：whitelist 模式
│  └─ whitelist.conf.example     # 应用白名单示例（仅示例包名，无真实设备清单）
├─ scripts/
│  ├─ render-config.py           # 生成私有 runtime.yaml + secret（支持 1 或 2 个订阅）
│  ├─ build_module.py            # 下载/校验 mihomo 并打包 Magisk zip
│  └─ refresh_sub.sh             # 手机上手动立即刷新全部/指定 provider
├─ docs/
│  └─ ROUTING.md                 # 分流、DNS、节点池、自动故障切换详解
├─ controller-app/               # 原生 Android 控制器（纯 Java，无 AndroidX/第三方依赖）
│  └─ app/src/main/java/dev/tproxy/controller/MainActivity.java
├─ tests/
│  ├─ host/run.sh                # 隔离的 shell 生命周期/安全回归测试（WSL/Linux）
│  └─ test_tooling.py            # Python 构建/渲染脚本测试
├─ .gitignore                    # 忽略真实凭据、节点缓存、实际白名单等
├─ LICENSE                       # GPLv3
└─ README.md
```

## 快速开始

### 1. 安装模块

从 [Releases](https://github.com/ipconfig2023/android-mihomo-tproxy/releases) 下载 `TProxyMeta-mihomo-v1.19.35-arm64.zip`，在 Magisk App 中「从本地安装」后重启。首次启动模块处于停用状态，不会立即改网络。

也可以自行构建（需要 Python 3）：

```bash
python scripts/build_module.py
# 或使用已下载的二进制
python scripts/build_module.py --mihomo /path/to/mihomo-android-arm64
# 产物：dist/TProxyMeta-mihomo-v1.19.35-arm64.zip
```

构建脚本会校验官方 v1.19.35 二进制的 SHA-256；仓库不存储 64MB 二进制。

### 2. 本地生成私有运行配置

```bash
python -m pip install pyyaml

# 只用一个订阅
python scripts/render-config.py \
  --subscription-url "https://机场A.example/api/v1/client/subscribe?token=REPLACE" \
  --out-dir build

# 同时接入两个订阅（实测模式）
python scripts/render-config.py \
  --subscription-url   "https://机场A.example/api/v1/client/subscribe?token=REPLACE_A" \
  --subscription-url-2 "https://机场B.example/api/v1/client/subscribe?token=REPLACE_B" \
  --out-dir build
```

生成：

- 订阅地址默认只接受 `https://`；明文 `http://` 会被拒绝，只有显式 `--allow-http` 才放行（本地测试用，token 不应明文传输）。
- `build/runtime.yaml`：真实订阅 URL 写入 `proxy-providers.ovo.url` / `mj.url`，两个 provider 都是 `interval: 86400`、`proxy: DIRECT`、HTTPS 健康检查、自动剔除流量/到期等伪节点；API secret 随机生成且固定为 32 位十六进制；首行写入 `# tproxy-runtime: generated-by-render-config-v1` provenance 标记，设备端只接受带该标记的渲染产物。
- `build/secret`：同一条 API secret，用于写入手机 `/data/adb/tproxy_meta/secret`。

第二个订阅可省略：脚本会删除 `mj` provider 及所有组里的 `mj` 引用，得到合法的单 provider 配置。`build/` 已被 `.gitignore` 忽略，脚本不会打印 URL 或 secret。

> **从 v2.1.0 升级到 v2.1.1：** 新模块只接受带 provenance 标记的渲染产物。请用新版 `render-config.py` 重新生成 `runtime.yaml` 与 `secret` 并同时覆盖手机上的两个文件（可传 `--secret` 沿用旧 secret，或使用新随机值），再 `ctl.sh reload`。旧版无标记的 runtime 会被 preflight 拒绝，这是有意的 fail-closed 行为。

模板不写死个人节点名。`🔰 节点选择` 是原生 `select`，提供三种入口：默认首项 `⚡ 低延迟自动` 是原生 `url-test`，`use: [ovo, mj]` 仅纳入未按名称过滤的原始 Provider；每个原始 Provider 自带的 `health-check`（300 秒、`gstatic/generate_204`）负责测速，组参数 `interval:300`、`tolerance:80`、`timeout:5000`、`max-failed-times:3`、`lazy:false`，只在另一节点比当前快超过 80ms 时切换，抑制几毫秒抖动。`♻️ 稳定回退` 是原生 `fallback`，`use: [ovo_stable, mj_stable, ovo, mj]`，当前节点正常时保持，失败/超时后按候选顺序选择第一个可用节点，不比较全体延迟；关键词只用于构造候选池，不证明节点质量。`🚥 故障转移` 是独立的原生 fallback，人工点选节点后为手动锁定。项目不实现自定义加权评分、不使用未确认支持的 `type: smart`；UI 仅展示内核最近测速延迟、可用状态与 60 秒刷新，不声称 ping、丢包率、带宽或 UDP 质量。

> 订阅返回完整的 Clash 配置也能直接作为 provider：mihomo 会读取其中的 `proxies` 列表。实测一个订阅原始 43 条，剔除 2 条提示后剩 41 条；另一个原始 23 条，剔除 7 条后剩 16 条。

### 3. 准备应用白名单（决定哪些 App 进入代理）

仓库只提供示例 [config/whitelist.conf.example](config/whitelist.conf.example)。复制到本地被忽略的路径并编辑：

```bash
cp config/whitelist.conf.example build/whitelist.conf
# 编辑 build/whitelist.conf：一行一个包名
```

原则：

- 只放需要访问境外的 App：浏览器（Chrome/Edge 等）、海外通讯社交、海外 AI、海外券商/加密、eSIM、已安装的 Google 组件等。
- 国内 App 全部留在外面：微信/支付宝/淘宝/京东/美团/滴滴/抖音/B站/小红书/国内银行/政务/运营商/系统工具等。
- 未列入白名单的 App 默认直连，包括以后新安装的 App。
- 查看手机包名：`adb shell pm list packages | grep 关键字`。

> 实际白名单会暴露安装了哪些 App，属于设备隐私。仓库不包含它，`.gitignore` 已忽略 `whitelist.conf`。

### 4. 写入手机（Git Bash / WSL / Linux 终端）

假设模块已安装并重启过，`adb devices` 能看到设备：

```bash
# 运行配置与 secret
adb push build/runtime.yaml /data/local/tmp/tm_runtime.yaml
adb push build/secret /data/local/tmp/tm_secret
adb shell 'su -c "mkdir -p /data/adb/tproxy_meta/profiles/main/workdir /data/adb/tproxy_meta/run /data/adb/tproxy_meta/geo"'
adb shell 'su -c "cp /data/local/tmp/tm_runtime.yaml /data/adb/tproxy_meta/profiles/main/runtime.yaml; cp /data/local/tmp/tm_secret /data/adb/tproxy_meta/secret; chmod 600 /data/adb/tproxy_meta/profiles/main/runtime.yaml /data/adb/tproxy_meta/secret; rm -f /data/local/tmp/tm_runtime.yaml /data/local/tmp/tm_secret"'

# 应用白名单
adb push build/whitelist.conf /data/local/tmp/tm_whitelist.conf
adb shell 'su -c "cp /data/local/tmp/tm_whitelist.conf /data/adb/tproxy_meta/whitelist.conf; chmod 600 /data/adb/tproxy_meta/whitelist.conf; rm -f /data/local/tmp/tm_whitelist.conf"'

# 模式：whitelist + 开机恢复
adb push config/state.conf.example /data/local/tmp/tm_state.conf
adb shell 'su -c "cp /data/local/tmp/tm_state.conf /data/adb/tproxy_meta/state.conf; chmod 644 /data/adb/tproxy_meta/state.conf; rm -f /data/local/tmp/tm_state.conf"'

# 刷新订阅辅助脚本（可选）
adb push scripts/refresh_sub.sh /data/local/tmp/refresh_sub.sh
adb shell 'su -c "cp /data/local/tmp/refresh_sub.sh /data/adb/tproxy_meta/refresh_sub.sh; chmod 700 /data/adb/tproxy_meta/refresh_sub.sh; rm -f /data/local/tmp/refresh_sub.sh"'
```

> Windows PowerShell 下 `adb shell 'su -c "..."'` 的引号规则不同；可在 Git Bash / WSL 执行，或直接用 Termux 在手机上编辑这些文件。

#### geo 数据

模板规则使用 `GEOIP,CN`、`GEOSITE,cn/private`。手机已装 FlClash 时可直接复制它的数据（路径以实际安装版本为准）：

```bash
adb shell 'su -c "cp /data/user/0/com.follow.clash/files/GEOIP.metadb /data/adb/tproxy_meta/geo/geoip.metadb; cp /data/user/0/com.follow.clash/files/GEOSITE.dat /data/adb/tproxy_meta/geo/geosite.dat; chmod 644 /data/adb/tproxy_meta/geo/*"'
```

缺少 geo 文件时 mihomo 首次启动会从 [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat/releases) 自动下载；网络受限时建议先在电脑下载并用 `adb push` 放到 `/data/adb/tproxy_meta/geo/`，文件名 `geoip.metadb`、`geosite.dat`。模块 `lib.sh` 会把它们软链接进 `profiles/main/workdir/`。

#### 启动

```bash
adb shell 'su -c "sh /data/adb/modules/tproxy_meta/ctl.sh reload >/dev/null"'
adb shell 'su -c "sh /data/adb/modules/tproxy_meta/action.sh"'
```

应看到 `Runtime State: active`、`App Mode: whitelist`、`Mihomo PID: <非空>`。`RESTORE_ON_BOOT=1` 时以后重启自动恢复。

### 5. 验证

```bash
# 状态
adb shell 'su -c "sh /data/adb/modules/tproxy_meta/action.sh"'

# 白名单数量与内容（不要公开分享实际清单）
adb shell 'su -c "sh /data/adb/modules/tproxy_meta/ctl.sh get-packages whitelist | grep -c \"^[^#]\""'
```

在手机浏览器（Chrome 已列入白名单）访问 `https://www.google.com/generate_204`、`https://api.ipify.org` 应正常；访问百度等国内站点应直连且很快。用 mihomo 连接日志可看到白名单 App 的链如：

```text
节点名 > ♻️ 自动选择 > 🔰 节点选择 > 🐟 漏网之鱼
```

非白名单 App 的连接不会出现在 mihomo 连接列表里。

## 日常使用

```sh
sh /data/adb/modules/tproxy_meta/action.sh                 # 状态
sh /data/adb/tproxy_meta/refresh_sub.sh                    # 立即刷新全部 provider
sh /data/adb/tproxy_meta/refresh_sub.sh mj                 # 只刷新指定 provider
sh /data/adb/modules/tproxy_meta/ctl.sh stop >/dev/null    # 停用并撤规则
sh /data/adb/modules/tproxy_meta/ctl.sh start >/dev/null   # 启动
sh /data/adb/modules/tproxy_meta/ctl.sh reload >/dev/null  # 重载（改配置后）
touch /data/adb/modules/tproxy_meta/disable                # 应急停用（6 秒内生效，重启后保持）
rm -f /data/adb/modules/tproxy_meta/disable                # 解除应急停用
```

日志：`/data/adb/tproxy_meta/run/daemon.log`、`mihomo.log`、`last_error`。

### Android 控制器 UI

`dist/TProxyController-v1.6.0.apk` 是原生控制台（包名 `dev.tproxy.controller`，versionCode 17 / versionName 1.6.0，minSdk 26，targetSdk 35，约 81 KB，使用独立 release keystore 签名，仅侧载）。发布证书 SHA-256 指纹：`5367d369d1ef5ecd2bba341dbbc5db9fa78a81bedfd6900fe22f5e23ade2cfc2`。仓库为公开仓库，代码、发布资产与文档均可公开访问。v1.6.0 起主页面、弹窗、列表及输入区的页面背景统一为纯白 `#FFFFFF`（仍保留浅蓝选中态、浅蓝状态胶囊、灰色细描边）。界面为白色背景 + 正蓝色（Royal Blue `#1D4ED8` / `#2563EB`）强调色、浅蓝选中态、深蓝文字的浅色卡片式单屏；v1.6.0 使用用户提供的蓝色放射图标，运行状态为独立绿色呼吸灯圆点（透明度与轻微缩放循环，暂停页面时停止动画）。

```text
┌────────────────────────────────────────────┐
│ TProxy 控制台                  ● 运行中    │
│                                            │
│ ┌ 关闭代理 ┐ ┌ 分应用代理 ┐ ┌ 全局代理 ┐   │
│ └──────────┘ └───────────┘ └───────────┘   │
│ 分应用代理运行中 · 白名单 99 个应用        │
│                                            │
│ ┌ 当前节点                全部节点 57 › ┐  │
│ │ 🇯🇵 日本                    [ 73 ms ] │  │
│ │ 日本JP-HY2                            │  │
│ │ 协议 Hysteria2 · ● 可用               │  │
│ │ AI 线路：🇺🇸 美国 · US洛杉矶… · 45 ms   │  │
│ └───────────────────────────────────────┘  │
│                                            │
│ ☁ 机场订阅管理           2 个机场 · 管理 › │
│                                            │
│ 应用代理白名单                   已选 99   │
│ [ 搜索应用名或包名        ] [✓] 仅看已选   │
│ ┌────────────────────────────────────────┐ │
│ │ [icon] ChatGPT        com.openai... [✓]│ │
│ │ [icon] Chrome         com.android... [✓]│ │
│ │ [icon] 微信           com.tencent... [ ]│ │
│ │                 …                      │ │
│ └────────────────────────────────────────┘ │
│ ● 有未保存更改   [全选可见][清空可见][保存并应用] │
└────────────────────────────────────────────┘
```

- **关闭代理**：`ctl.sh mode off`，停止 mihomo、撤掉 iptables/ip rule、恢复 Private DNS 原值；其它 App 直连。
- **分应用代理**：`ctl.sh mode whitelist`，`ENABLED=1 + APP_MODE=whitelist + PROXY_MODE=rule`，只有白名单 UID 进入 mihomo，未勾选 App 完全绕过。
- **全局代理**：`ctl.sh mode global`，`ENABLED=1 + APP_MODE=all + PROXY_MODE=global`；先通过本机认证 API 把内置 `GLOBAL` 组绑定到 `🔰 节点选择`（其首项为 `⚡ 低延迟自动`），再切换 global 模式，因此所有普通应用都走当前选中的代理出口。mihomo 自身、VPN App 等既有豁免仍保留。
- **白名单直接编辑**：后台用 PackageManager 读取已安装应用（含系统 App），显示图标、名称、包名并支持搜索和「仅看已选」；勾选/取消只改本地待保存状态，点击「保存并应用」才通过 stdin 写入 `ctl.sh ui-set-whitelist`，避免每点一次都重装规则。保存后立即重新计算 UID 规则；在全局/关闭模式下保存只更新白名单，不改变当前模式。
- **快速状态**：`ctl.sh ui-status` 只读 state.conf/PID/文件计数，不调用 `cmd package list/query-services`，UI 打开和切换后的状态读取不等同于慢速完整 `status`。所有返回值不含 API Secret。
- **当前节点与全部节点（v1.2.0 / 模块 v2.3.0）**：首页节点卡片显示 `🔰 节点选择` 沿 `now` 链解析出的实际主出口、归属地、协议、最近一次延迟、可用状态，以及独立的 AI 线路摘要；延迟颜色分档（≤180ms 正蓝色、≤400ms 橙色、更高红色），不可用/未测速单独标识。点击卡片打开全部真实代理节点窗口（不包含 Selector/Fallback 组和 DIRECT/REJECT 等内置项），每行显示地区旗帜、节点完整名称、协议、延迟、可用状态，并把当前主出口和 AI 出口排在前面、标注「当前」「AI」。节点信息每 60 秒自动刷新，模式切换后也会立即重读。`ctl.sh ui-nodes` 在后端用本机认证分别读取 `/proxies`（分组 `now` 链）与 `/providers/proxies`（仅 `vehicleType=HTTP` 的真实节点），原始响应只写入 600 私有临时文件并交给 `module/nodes.awk`；AWK 去重后重新生成仅含 `name/type/region/delay/alive` 的白名单 JSON，路径解析结果仅含 `group/selected/exit/type/region/delay/alive`。原始 JSON 的密码、UUID、Secret、Token、URL、额外字段都不会输出，临时 auth/两个响应文件用后即删。已用 Ace6 真实 API 响应验证输出 57 个节点，当前主出口 `日本JP-HY2`、归属地日本、Hysteria2、206ms。
- **手动选择主节点（v1.6.0 / 模块 v2.5.0）**：点击首页当前节点卡片打开全部节点窗口，直接点击任意节点即可将其设为 `🔰 节点选择` 的当前主出口并清除旧连接，使现有 App 连接重新经新节点建立；窗口顶部提供选择原生策略组的入口：`⚡ 低延迟自动`（url-test，80ms 容差）、`♻️ 稳定回退`（fallback，按顺序故障回退）、`🛡 故障转移`；点选真实节点为手动锁定。当前策略在首页节点卡片上明确标注。目标节点名通过 stdin 交给 `ctl.sh ui-select-node`，后端仅允许修改固定主选择组，节点名经 JSON 转义并限制长度；不返回原始 API 响应。 v2.5.1 修复 Android toybox `tr` 多段八进制字符集误把 `-`、`_` 改为空格的问题，改为 AWK 逐字节过滤控制字符并保留节点名全部 ASCII 标点；失败时明确显示「节点已失效或不在主选择列表中」。
- **机场订阅管理（v1.6.0 / 模块 v2.4.1）**：首页「机场订阅管理」入口打开管理窗口，列出机场名称、内部 ID、当前节点数/活跃数；每行提供「更新 / 检测」，顶部提供「全部更新并检测」、右上角「添加机场」、每行「删除」。添加时输入显示名称和完整 HTTPS Clash 订阅 URL，后端保存到 root-only 600 `airports.tsv`（id、名称、URL），URL 永不回显 UI/日志；删除至少保留一个机场；删除会移除该机场节点、稳定池与 AI 池 provider 缓存并重启内核。
- 动态机场后端：`ctl.sh airports-list|airport-add|airport-delete|airport-refresh`。`airport-add` 只从 stdin 读取名称和 URL，生成 `air1` 等安全 ID；`airport-refresh <id>` 通过本机认证 API 依次 PUT 刷新原始、`_stable`、`_ai` 三个 provider（每个失败最多重试 3 次，单次 API 超时 20 秒），返回 `original/stable/ai` 三个独立 `{ok,attempts}` 状态与整体 `ok/full/refreshed`。UI 在全部成功时显示「全部成功 · 原始✓ 稳定✓ AI✓」，部分 provider 成功时显示「部分成功 · 原始… 稳定… AI…」，全部失败显示「全部失败」；原始 provider 失败时整体 `ok=false`，仅副本失败时整体仍可用但以警告色提示部分成功。`module/runtime.awk` 从 `module/runtime.static.yaml` 布局和 `airports.tsv` 重新生成完整 runtime（每个机场一个原始 provider + 稳定协议副本 + AI 地区副本，自动组/AI 组按注册顺序过滤副本优先、原始主 provider 最后兜底），新 runtime 先经语义校验和 mihomo `-t` 再替换，启动失败自动回滚 registry/runtime。首次管理时自动从现有 `ovo/mj` runtime 迁移注册表，旧 runtime 备份到 `runtime.pre-airports.bak`。
- **订阅 URL 严格校验（v2.4.1）**：`scripts/render-config.py` 的 `validate_url()` 与设备端 `module/urlvalidate.awk` 使用同一规则，并经同一畸形矩阵测试：只接受 12–2048 字符的可打印 ASCII HTTPS URL；拒绝空主机、非法 DNS 标签/数字 IP/方括号 IPv6、非法或空端口、URL authority 内嵌用户名/密码、任何空白/控制字符、非 ASCII Unicode（含 U+200B/U+202E/U+2060/BOM 等格式字符）、反斜杠与非法标点、不完整 `%xx` 转义和占位符（`your-airport.example`、`YOUR_SUBSCRIPTION_TOKEN`、`__SUBSCRIPTION_URL`、`YOUR_TOKEN_HERE`、`REPLACE_WITH_`、`CHANGE_ME`、`PLACEHOLDER` 等）。设备端 URL 仅从 stdin 交给 AWK，不出现在校验器 argv。
- **API Secret 传递与统一清理**：`runtime.awk` 不再接受 `-v secret=<值>`/环境/命令行 Secret，只接收 `secret_file` 路径并直接读取 root-only mode 600 的 Secret 文件，在 BEGIN 校验文件仅一行 32 位十六进制。`mihomo_curl_auth_config`、`mihomo_api_request`、`mihomo_nodes_snapshot`、`airports_commit_registry`（以及 API 代理和 `airports` 添加/删除临时注册表）全部把私有认证/响应/runtime/rollback 路径登记到统一临时文件管理器；正常返回按路径注销并删除，EXIT/HUP/INT/TERM trap 兜底清理，覆盖认证写入失败、curl/HTTP 失败、磁盘重定向失败、校验失败和信号中断。daemon 自带 trap 在 cleanup 开头调用同一清理器，uninstall hook 也清理残留。Host 回归用阻塞 gawk FIFO 读取 `/proc/<pid>/cmdline`，确认只有 Secret 文件路径、没有 32 位 Secret 字节。
- **持久备份策略**：`/data/adb/tproxy_meta/runtime.pre-airports.bak` 是首次成功提交动态机场前旧 runtime 的持久回滚基线，mode 600；正常增删机场、校验失败、启动失败回滚或信号清理都不会删除它（与瞬态 `airports.rollback.*`/`runtime.rollback.*` 明确分离）。模块卸载 hook 调用 `cleanup_uninstall_airport_state` 删除该备份、`airports.tsv`、runtime 临时文件及 auth/API/nodes 临时残留。
- **模式结果判定**：独立的 `ModeResult.isApplied()` 按目标模式校验最终状态；关闭代理成功条件是 `mode=off && enabled=false && mihomoRunning=false && runtimeState=stopped`，不会再拿 `runtimeState=="active"` 误判为失败。
- **自身 UID 豁免**：`APP_PKGS` 同时包含新控制器 `dev.tproxy.controller` 与旧上游包 `io.github.igngserver.tproxymeta`；解析后合并去重为 `OWN_UIDS`，在 IPv4 mangle、DNS nat 重定向和 IPv6 filter 三处逐 UID 加入 RETURN，避免控制器在全局/白名单模式下被代理。
- **权限**：App 只调用 `su -c sh /data/adb/modules/tproxy_meta/ctl.sh …`，不读取/保存 mihomo Secret，不直接访问订阅 URL。首次使用由 Magisk/KernelSU 弹出 Root 授权；`QUERY_ALL_PACKAGES` 仅用于在白名单编辑器显示全部已安装应用。

构建（需要 JDK 17+、Android SDK Platform 35、Build-Tools 35.0.1；本仓库不提交本机 `local.properties`）：

```sh
cd controller-app
./gradlew assembleRelease   # 或 Windows: gradle.bat assembleRelease
# 输出 app/build/outputs/apk/release/app-release.apk
```

当前 APK 位于公开仓库 Releases 的 `v2.7.0` 资产中，也可在本地 `dist/TProxyController-v1.6.0.apk` 找到（`dist/` 被 Git 忽略）。签名密钥不提交到仓库，签名通过环境变量注入；没有注入时 release 构建只生成 unsigned APK，绝不会回退到 debug 签名。CI 工作流模板位于 `controller-app/ci/controller-release.yml`（仓库维护者需用具备 `workflow` scope 的凭据把它复制到 `.github/workflows/controller-release.yml` 才会由 GitHub Actions 执行）；它通过 GitHub Secrets 注入 keystore/密码，执行 `apksigner verify --verbose --print-certs`、证书指纹比对和 `sha256sum` 校验。详见 `controller-app/RELEASE_SIGNING.md`。

### 订阅更新与节点失效

- 每个 provider `interval: 86400`：每天重新拉取；开机先使用本地缓存启动，后在后台按周期刷新。
- 节点列表来自各机场的 `proxies`；缓存文件 `profiles/main/workdir/ovo_provider.yaml`、`mj_provider.yaml` 含节点密码，权限 600，不可提交或外传。
- 手动刷新走 mihomo API `PUT /providers/proxies/<name>`，不断网、不重启内核。某机场临时返回 503 时，该 provider 保留上次缓存节点，其它 provider 不受影响，后续周期继续重试。
- 默认 `⚡ 低延迟自动` 是原生 `url-test`，候选为无过滤的原始 Provider，Provider 自带 health-check；`♻️ 稳定回退` 是原生 `fallback`：先尝试 `ovo_stable/mj_stable` 关键词副本，再按顺序使用原始 `ovo/mj`，只保证优先级容灾，不声称最低延迟或真实稳定性评分。官方 mihomo v1.19.35 实际运行中把所有副本过滤设为不匹配后，副本节点数均为0，主组自动选中原始池节点、共57个候选且无 `COMPATIBLE`。
- **ChatGPT / OpenAI** 走 `🤖 人工智能`（`fallback`），顺序 `use: [ovo_ai, mj_ai, ovo, mj]`：前两个 provider 副本用通用地区词（新加坡/日本/台湾/美国/英国/德国/荷兰/加拿大/法国/韩国/澳洲/印度/印尼/马来西亚/泰国/越南及 SG/JP/TW/US/UK/DE/NL/CA/FR/KR/AU/IN/ID/MY/TH/VN 等）加稳定协议关键词宽泛匹配，排除香港/HY2 等不可用候选；后两个是原始主 provider 池，若 AI 副本为空或全部失效仍保有全部主节点，不会出现空组或 `COMPATIBLE`。官方 mihomo 实际运行已测 `chatgpt.com` HTTP 200、无令牌 OpenAI API HTTP 401；当前手机离线，仍运行上一版已验证 ChatGPT 的配置，待重连后部署本通用 provider 副本版本并做手机复测。
- 订阅新增、删除或重命名节点后无需改配置；组只引用稳定组名并通过 `use` 自动纳入节点。
- 订阅链接更换（token 重置）时：重新执行第 2、4 步渲染并覆盖 `runtime.yaml`，再 `ctl.sh reload`。

## 安全与隐私清单

- 订阅 URL 通常内嵌 token，等价于账号凭据；本仓库只保存 `__SUBSCRIPTION_URL__` / `__SUBSCRIPTION_URL_2__` 占位符。
- 下列文件/目录绝不进 git：`build/`、`runtime*.yaml`、`secret`、`*_provider.yaml`、`*_url.txt`、实际 `whitelist.conf`/`blacklist.conf`/`state.conf`、从手机拉取的 `config.yaml` / `profiles/` / `database.sqlite*` / `FlutterSharedPreferences.xml`。`.gitignore` 已覆盖这些名称。
- `.gitignore` 只是防误提交，不是加密。推送前仍应运行密钥扫描（如 `gitleaks detect`）并检查 `git diff --cached`。
- 若订阅 token 曾出现在截图、日志、公开仓库或聊天记录中，去机场面板重置订阅 token，然后重新渲染部署。
- `render-config.py` 生成的 API secret 只用于本机 `127.0.0.1:19093` 控制接口。`ctl.sh status` 的 JSON **不包含 secret**（只有 `apiSecretConfigured` 布尔值）。受限 `ctl.sh api` 只保留 `version`（重新投影为 `{"version":语义版本,"meta":bool}` 两个白名单字段）、`close-connections`（无 body）和 `refresh <provider>`（无 body）；`rules/connections/configs/proxies/providers` 原始透传全部移除。返回值不是对原始 JSON 做黑名单替换，而是严格字段白名单或完全丢弃 body，因此自定义认证字段和 `vless://` 等 URI 也没有输出面。所有经 loopback curl 的认证都写入 600 权限的临时 `--config` 文件，argv 中只有配置路径，调用后立即删除；`refresh_sub.sh` 同样使用临时 config 和 trap 清理。
- `read-profile`、`read-cmfa` 只返回 `{profile/kind|uuid, bytes, sha256}` 元数据，不再输出任何 YAML 内容；`get-profiles` 只枚举校验过的 profile 目录 ID；`save-profiles` 已完全删除，不再接受或写入任意 `index.json`；`test-config` 只返回 `{"ok":bool,"exitCode":n}`，mihomo 的原始错误文本不会回显。`redact_config_output` 已移除，结构化输出不依赖正则黑名单。自由文本日志只由 `redact.awk` 处理；若 BusyBox 或 redactor 文件不可用，`redact_stream` **fail-closed 拒绝输出并返回非零**，不再降级到不完整的 sed 规则。`redact.awk` 整段清除 `vless/vmess/ss/ssr/trojan/socks/hysteria/hy2/tuic/anytls/wireguard` URI、任意带 userinfo 的 URI，以及 `client-id/client-secret/private-key/api-key/cookie/...` 等自定义认证字段。
- `render-config.py` 使用 `urllib.parse.urlsplit()` 严格校验订阅 URL：只允许 http/https，拒绝首尾/嵌入空白、控制字符、格式字符、反斜杠、空主机、非法 hostname/端口、0/越界端口、authority 中嵌入账号密码；主机必须是合法 IP 或逐标签合法的 DNS/IDNA 名。错误信息不回显含 token 的原 URL。
- 实际应用白名单能反映安装了哪些 App；本仓库的 `config/whitelist.conf.example` 只是通用示例。
- 本方案解决“系统 VPN 标记 / tun 网卡 / DNS 特征”这类检测；root 本身是另一类检测面，需要 Shamiko、Zygisk 隐藏、Hide My Applist 等独立配置，本仓库不涉及。
- 不要同时启动 FlClash 等基于 `VpnService` 的客户端；一旦它建立 VPN，系统会重新出现 VPN 网络与状态栏图标。

## 相对上游的改动

基座脚本来自 [IGNGserver/tproxy-meta](https://github.com/IGNGserver/tproxy-meta)（GPLv3，上游模块 `2.0.0`），保留其 TPROXY 规则、守护进程、按 gid 豁免与 `ctl.sh`。本仓库的改动：

1. **Private DNS 可逆保管**：`apply_private_dns()` 修改前备份原 `private_dns_mode` 与原 `private_dns_specifier`，运行期间设 mode=off；`restore_private_dns()` 在 stop、uninstall、Wi-Fi auto-sleep、启动/规则失败时恢复原值（原值为 null 用 `settings delete`），失败则保留备份重试。
2. **生命周期统一与清理**：`stop_daemon()` 校验 PID/cmdline 后 TERM 等待并可按需 KILL；`cleanup_runtime_locked()` 统一撤销 iptables/ip6tables/ip rule、停止 mihomo/日志进程、恢复 DNS；`uninstall.sh` 不再依赖未定义 `dpid`；`service.sh` 捕获 `EXIT/TERM/INT/HUP` 且清理幂等；mihomo 崩溃后守护循环自动重启。
3. **状态接口安全**：`ctl.sh status` 移除 `secret` 字段；不再提供返回 secret 的通用命令，改为受限 `ctl.sh api` 网关（只允许固定只读/已知操作，认证留在 ctl 内部）；JSON 转义覆盖引号、反斜杠、CR/LF/TAB 与控制字符。
4. **PROXY_MODE 热切换**：`ctl.sh set PROXY_MODE` 通过 loopback API `PATCH /configs {"mode":...}` 即时生效并持久化到 state，失败回滚；不再 `sed -i` 修改 `runtime.yaml`。启动阶段也不再改写任何用户配置。
5. **配置生成/语义校验**：raw 配置保持只读；runtime 是由 PyYAML 渲染的独立派生文件，首行带 `generated-by-render-config-v1` provenance 标记，设备端只接受带标记的渲染产物。该标记是格式/来源约定，**不是密码学签名**，不用于防御已取得 root 的主动篡改者；防篡改依赖 root-only 600 权限和模块签名/启动完整性。`commit-profile`、`write-profile runtime`、`test-config`、启动 preflight 都强制校验该标记以及 `mode: rule`、`tproxy-port: 7893`、`mixed-port: 7890`、`dns.listen: 127.0.0.1:1053`、`external-controller: 127.0.0.1:19093`、`tun.enable: false`、`ipv6: false`、`dns.ipv6: false`、`allow-lan: false`、secret 为 32 位十六进制且一致等；缺字段/端口被改/公网监听/secret 不匹配都拒绝。
6. **UID 与接口动态化**：优先解析 `cmd package list packages -U`（取主 UID，忽略多用户后缀），失败回退 `/data/system/packages.list`；Wi-Fi SSID 与活动接口动态识别，不再硬编码 `wlan0`。
7. **IPv6/热点边界明确**：IPv4-only 拦截；白名单 App 的外部 IPv6 被 `ip6tables REJECT` 强制回落 IPv4，非白名单 IPv6 不变；不做 IPv6 代理；热点客户端流量不代理，状态 JSON 与文档明确标注。
8. **启动/回滚/日志加固**：preflight 检查工具、`redact.awk`、状态、语义配置和 TPROXY 支持；任何启动/模式应用/规则失败都撤销半成品规则、停止进程并恢复 DNS；日志经外部 `redact.awk` 进程脱敏，API secret 用 `index()` 字面量替换而非正则；启动前等待 redactor 存活/归属健康检查，启动后再次确认，避免 FIFO 无 reader 阻塞；停止 redactor 前校验 `/proc/PID/cmdline` 归属，防止 PID 复用误杀；关闭继承锁 fd 防止 ctl 卡死。
9. **工具链与测试**：`build_module.py` 对任何 mihomo 版本都要求 SHA-256（仅内置 v1.19.35，其他版本必须 `--sha256`）；`render-config.py` 默认 HTTPS-only；`refresh_sub.sh` 校验 provider 标识并加连接/总超时与重试；新增 host 测试与 Python 测试。
10. **多订阅与分流**：运行配置支持多个 HTTP `proxy-providers` 每天更新、自动排除伪节点；主 provider 之外增加通用关键词过滤副本 `ovo_stable/mj_stable/ovo_ai/mj_ai`；主自动提供原生 url-test 低延迟与 fallback 稳定回退双策略，AI 选择使用 fallback，顺序为“过滤副本优先、原始主 provider 池兜底”，不再写死作者节点名，也不依赖可能产生 `COMPATIBLE` 的空组过滤；默认 `APP_MODE=whitelist`，国内 App 在 iptables 层直接绕过。

## 测试

Python 工具链测试（需要 PyYAML；JDK 可用时还会编译并运行控制器 `ModeResult` 的 15 条 JVM 回归断言，当前共 32 项）：

```bash
python -m unittest discover -s tests -p 'test_*.py' -v
```

隔离的 shell 生命周期测试在 Linux/WSL（需要 `dash`、`gawk`、`flock`、`mkfifo`、`python3`）运行，不触碰真实 iptables/网络。Git Bash/MSYS 兼容运行时可用 `LC_ALL=C`、Python UTF-8 包装和无锁 `flock` 兼容桩运行除 Linux `os.fork` zombie 用例外的同一套件：

```bash
bash tests/host/run.sh
```

覆盖：语义校验（tun/端口/DNS/监听地址/secret 错误）、通用地区/协议过滤在其他机场命名上的匹配与空匹配 fallback 结构、组引用无环、Python/AWK 共同接受/拒绝的严格订阅 URL 矩阵（空主机、非法 hostname/IP、非法/空端口、userinfo、空白/控制符/Unicode 格式字符、反斜杠、非法百分号转义、占位符、合法 IPv6/端口/punycode）且不泄露 token、节点 JSON 引号/反斜杠/换行/控制符、空 history、重复节点首值、缺失/空 name/type、1500 节点大池、UID 获取优先级与回退、新控制器与旧上游包 UID 合并并按 IPv4 mangle/DNS nat/IPv6 filter 三处豁免、Private DNS 备份/恢复/null 原值/写入失败回滚、白名单 IPv4/DNS 转发与 IPv6 REJECT 规则、状态 JSON 无 secret 与恶意 SSID 转义、日志脱敏（含 vless/vmess/ss/trojan/socks URI 与 client-id/client-secret/api-key 自定义字段）、BusyBox/redactor 缺失时 fail-closed 无输出、严格 API 字段投影、curl 认证 config 600 权限与 argv 无 Secret、`/proc/<pid>/cmdline` 无 Secret、auth/API/nodes/runtime transaction 临时文件在正常/失败/TERM/磁盘写入失败下清理、持久备份跨失败保留及卸载清理、配置读取仅元数据、ui-nodes 节点快照白名单字段/归属地/延迟与原始凭据不泄漏、动态机场注册表生成三份 provider/新机场/删除回退/原主池兜底、save-profiles 已删除且不修改 index.json、test-config 成功/失败不回显原始错误、PROXY_MODE 热切换与失败回滚、runtime.yaml 保持不变、重载、代理进程 SIGKILL 后 watchdog 恢复、stop 恢复设置、TERM trap 清理、uninstall 清理、启动/模式/规则失败回滚、refresh 私有认证配置/参数校验/超时/重试、UI 后端 off/global/whitelist 与白名单 stdin 保存。另有 `ModeResultTest` 覆盖关闭代理成功后不应误报失败、whitelist/global 成功/失败边界。

## 许可

GPLv3。见 `LICENSE`。mihomo 由其各自作者维护，遵循其自身许可证；构建脚本从官方 Release 下载并校验 SHA-256，不在仓库内分发二进制。


## v2.6.1 审核修正补充

- `🤖 人工智能` 外组是原生 fallback，候选为 `[🧠 AI候选, ⚡ 低延迟自动]`。`🧠 AI候选` 是带 `filter` 的原生 url-test，`empty-fallback: REJECT` 只用于内层空池；内层无可用节点时外组回退普通低延迟自动，不再直接让 AI 流量 REJECT。
- `nodes.awk` 以 `provider_id + name` 为身份，输出 `id/provider/name`；不同机场同名节点都会保留，UI 显示 `[机场显示名] 节点名`。
- `alive` 只取 Mihomo 当前字段，不再因历史 `delay>0` 强制改为 true；延迟与当前可用状态分开显示。
- 原生 url-test 只代表对 `gstatic/generate_204` 的 HTTP 延迟，不声称下载速度、丢包、UDP、长连接或具体业务质量；tolerance=80 意味着不保证绝对最低延迟。真机动态行为未验证前保持 prerelease。


## v2.7.0 审核修正

- Provider 层 `override.additional-prefix: "[机场显示名] "` 让 Mihomo 中真实节点名带上机场前缀；UI 点击仍把该真实唯一名称传给 `ui-select-node`，不需要把虚拟 `provider:name` 直接提交给 API。
- Provider 可用计数只依据当前 `alive:true`；节点明细新增 `hasHistory`，不可用但存在历史延迟时分别显示“当前不可用”和最近延迟。
- `alive:false` 或 `delay<=0` 的节点点击后提示并禁止手动选择，不发送 PUT。
- 只有主 `⚡ 低延迟自动` 保持 `lazy:false`；稳定回退、故障转移、负载均衡、AI 候选与外层 AI 回退 `lazy:true`，复用 Provider 300 秒健康检查结果。
- `🎯 全球直连`、电报、游戏、微软、苹果、漏网之鱼等固定业务选择组不再无条件引入全部 Provider；只有主选择、自动组、负载均衡等需要节点成员的组启用 `include-all-providers`。
- 尚未完成 v2.7.0 真机动态验证，发布仍为 prerelease。
