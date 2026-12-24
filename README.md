# Android Root TProxy：mihomo 透明代理（不占用 VPN 槽位）

在已 root 的 Android 手机上，以 Magisk 模块方式运行 mihomo，通过 `iptables` + `TPROXY` 接管代理流量：不创建 `VpnService`、不占用系统 VPN 槽位、不出现状态栏钥匙图标、不创建 tun 网卡。

**默认采用应用白名单制**：只有白名单里的境外 App 才进入 mihomo；国内 App 以及其它未列入白名单的 App 在 iptables 层直接绕过，完全不经过代理内核。订阅节点支持多个机场、每天自动更新，主选择默认指向自动测速组，节点失效时自动切换。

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
                           └─ 其余 → 🔰 节点选择 → ♻️ 自动选择 → 最低延迟存活节点

白名单内 App 的 DNS：nat OUTPUT 重定向 53 → mihomo 127.0.0.1:1053（redir-host）
非白名单 App 的 DNS：不重定向，系统原生解析
service.sh：开机关闭 Android 私人 DNS（DoT），避免绕过 DNS 劫持；等待 IPv4 路由后启动
mihomo 自身：uid 0 / gid 23333，iptables 按 gid 豁免，节点/订阅/DoH 流量不回环
```

`tun.enable` 保持 `false`。详细的分层说明、iptables 规则、故障切换与安全边界见 [docs/ROUTING.md](docs/ROUTING.md)。

## 目录结构

```text
.
├─ module/                       # Magisk 模块源文件（脚本 + module.prop + META-INF）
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

- `build/runtime.yaml`：真实订阅 URL 写入 `proxy-providers.ovo.url` / `mj.url`，两个 provider 都是 `interval: 86400`、`proxy: DIRECT`、HTTPS 健康检查、自动剔除流量/到期等伪节点；API secret 随机生成。
- `build/secret`：同一条 API secret，用于写入手机 `/data/adb/tproxy_meta/secret`。

第二个订阅可省略：脚本会删除 `mj` provider 及所有组里的 `mj` 引用，得到合法的单 provider 配置。`build/` 已被 `.gitignore` 忽略，脚本不会打印 URL 或 secret。

模板中的主选择默认是 `🔰 节点选择 → ♻️ 自动选择`（`url-test`，每 300 秒测 `https://www.gstatic.com/generate_204`）。所有组同时 `use: [ovo, mj]`，节点改名/增删后分组无需改动。实测双订阅共 57 个真实节点（16 + 41），自动选择会在两个机场之间挑选当时最低延迟的存活节点，如香港/日本节点。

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

### 订阅更新与节点失效

- 每个 provider `interval: 86400`：每天重新拉取；开机先使用本地缓存启动，后在后台按周期刷新。
- 节点列表来自各机场的 `proxies`；缓存文件 `profiles/main/workdir/ovo_provider.yaml`、`mj_provider.yaml` 含节点密码，权限 600，不可提交或外传。
- 手动刷新走 mihomo API `PUT /providers/proxies/<name>`，不断网、不重启内核。某机场临时返回 503 时，该 provider 保留上次缓存节点，其它 provider 不受影响，后续周期继续重试。
- 主选择是 `♻️ 自动选择`（`url-test`，300 秒间隔）：节点挂掉后下一轮健康检查自动切换，不依赖固定新加坡/香港等地区。
- 订阅新增、删除或重命名节点后无需改配置；组只引用稳定组名并通过 `use` 自动纳入节点。
- 订阅链接更换（token 重置）时：重新执行第 2、4 步渲染并覆盖 `runtime.yaml`，再 `ctl.sh reload`。

## 安全与隐私清单

- 订阅 URL 通常内嵌 token，等价于账号凭据；本仓库只保存 `__SUBSCRIPTION_URL__` / `__SUBSCRIPTION_URL_2__` 占位符。
- 下列文件/目录绝不进 git：`build/`、`runtime*.yaml`、`secret`、`*_provider.yaml`、`*_url.txt`、实际 `whitelist.conf`/`blacklist.conf`/`state.conf`、从手机拉取的 `config.yaml` / `profiles/` / `database.sqlite*` / `FlutterSharedPreferences.xml`。`.gitignore` 已覆盖这些名称。
- `.gitignore` 只是防误提交，不是加密。推送前仍应运行密钥扫描（如 `gitleaks detect`）并检查 `git diff --cached`。
- 若订阅 token 曾出现在截图、日志、公开仓库或聊天记录中，去机场面板重置订阅 token，然后重新渲染部署。
- `render-config.py` 生成的 API secret 只用于本机 `127.0.0.1:19093` 控制接口；`ctl.sh status` 的完整 JSON 包含该 secret，不要原样发给别人。
- 实际应用白名单能反映安装了哪些 App；本仓库的 `config/whitelist.conf.example` 只是通用示例。
- 本方案解决“系统 VPN 标记 / tun 网卡 / DNS 特征”这类检测；root 本身是另一类检测面，需要 Shamiko、Zygisk 隐藏、Hide My Applist 等独立配置，本仓库不涉及。
- 不要同时启动 FlClash 等基于 `VpnService` 的客户端；一旦它建立 VPN，系统会重新出现 VPN 网络与状态栏图标。

## 相对上游的改动

基座脚本来自 [IGNGserver/tproxy-meta](https://github.com/IGNGserver/tproxy-meta)（GPLv3，模块 `2.0.0`），保留其 TPROXY 规则、守护进程、按 gid 豁免与 `ctl.sh`。本仓库的改动：

1. `module/service.sh`：开机后关闭 Android 私人 DNS（`private_dns_mode=off`）并清空 `private_dns_specifier`，防止 opportunistic DoT 绕过 53 端口 DNS 劫持。
2. `module/service.sh`：启动前等待系统安装可用 IPv4 路由，避免开机时 Wi-Fi 尚未关联导致 mihomo 解析节点域名失败。
3. 运行配置支持多个 HTTP `proxy-providers` 每天更新、自动排除伪节点；分组只用稳定组名 + `use`；主选择默认指向 `♻️ 自动选择` 实现跨机场自动故障切换。
4. 推荐并默认使用 `APP_MODE=whitelist`，国内 App 在 iptables 层直接绕过，不进入 mihomo。
5. 新增模板渲染脚本（单/双订阅）、模块构建脚本、多 provider 手动刷新脚本、白名单示例与分流文档。

## 许可

GPLv3。见 `LICENSE`。mihomo 由其各自作者维护，遵循其自身许可证；构建脚本从官方 Release 下载并校验 SHA-256，不在仓库内分发二进制。
