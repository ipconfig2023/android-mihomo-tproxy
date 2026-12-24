# Android Root TProxy：mihomo 透明代理（不占用 VPN 槽位）

在已 root 的 Android 手机上，以 Magisk 模块方式运行 mihomo，通过 `iptables` + `TPROXY` 接管全部应用流量：不创建 `VpnService`、不占用系统 VPN 槽位、不出现状态栏钥匙图标、不创建 tun 网卡。国内域名/IP 直连，其余走机场节点；机场订阅每天自动更新。

> 本仓库不包含任何真实订阅链接、订阅 token、节点密码或 API 密钥。所有真实凭据只应存在于你手机上的 `/data/adb/tproxy_meta/` 和本地被 `.gitignore` 忽略的 `build/` 目录。

## 已验证环境

- 机型：Redmi K50 Ultra（`22081212C` / `diting`），Android 17（SDK 37），arm64-v8a
- Magisk 31.1（31100），SELinux Enforcing
- 内核：`iptables v1.8.11 (legacy)`，支持 `TPROXY` target 与策略路由
- mihomo：v1.19.35 `android arm64 with_gvisor`
- 模块基座：IGNGserver/tproxy-meta 2.0.0
- 实测结果：Google `generate_204` 返回 204；YouTube、GitHub、百度均返回 200；百度直连约 0.2s；`dumpsys connectivity` 只有 WIFI/CELLULAR，无 VPN 网络；重启后自动恢复。

其它机型需要内核支持 `TPROXY` 且使用 legacy iptables；不保证所有 Android 发行版通用。

## 工作方式

```text
App socket
  └─ iptables mangle OUTPUT：按 uid/gid 豁免系统与 mihomo 自身，其余 TCP/UDP 打 fwmark 0x200000
       └─ ip rule pref 9000 → table 100 → local default dev lo
            └─ mangle PREROUTING：TPROXY → 127.0.0.1:7893（mihomo tproxy-port）
                 ├─ 国内规则 → DIRECT（从真实网卡发出，服务器看到真实宽带/蜂窝 IP）
                 └─ 其余 → proxy-provider 选中的机场节点

DNS：iptables nat OUTPUT 把非豁免的 53 端口重定向到 mihomo DNS 127.0.0.1:1053
     mihomo 使用 redir-host；国内域名走国内 DNS，国外域名走经代理的 DoH
     service.sh 关闭 Android「私人 DNS」并等待可用 IPv4 路由，避免 netd 用 DoT 绕过 DNS 劫持
mihomo 自身：以 uid 0 / gid 23333 运行，iptables 按 gid 完全豁免，避免回环
```

`tun.enable` 保持 `false`。mihomo 只开 `tproxy-port`、本地 `mixed-port`、本地控制 API 与本地 DNS 端口。

## 目录结构

```text
.
├─ module/                       # Magisk 模块源文件（脚本 + module.prop + META-INF）
├─ config/
│  ├─ runtime.example.yaml       # 带占位符的 mihomo 运行配置模板
│  └─ state.conf.example         # 模块开关/分流模式
├─ scripts/
│  ├─ render-config.py           # 用真实订阅链接渲染 runtime.yaml + secret（不回显密钥）
│  ├─ build_module.py            # 下载/校验 mihomo 并打包 Magisk zip
│  └─ refresh_sub.sh             # 手机上手动立即刷新订阅
├─ .gitignore                    # 忽略所有真实凭据与缓存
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
python scripts/render-config.py \
  --subscription-url "https://你的机场域名/api/v1/client/subscribe?token=你的token" \
  --out-dir build
```

生成：

- `build/runtime.yaml`：真实订阅 URL 已写入 `proxy-providers.ovo.url`，`interval: 86400`，API secret 已随机生成。
- `build/secret`：同一条 API secret，用于写入手机 `/data/adb/tproxy_meta/secret`。

`build/` 已被 `.gitignore` 忽略。渲染脚本不会打印 URL 或 secret。模板里的 provider 使用 `proxy: DIRECT` 拉取订阅，避免“尚未拿到节点就先把订阅请求发给代理组”的自环。

> 订阅返回的是完整 Clash 配置也没关系：mihomo 的 HTTP provider 会读取其中的 `proxies` 列表。实测 23 个条目中自动排除了 7 个「剩余流量/到期/重置/海外用户/纯IPV6」伪节点，保留 16 个真实节点。

### 3. 写入手机（Git Bash / WSL / Linux 终端）

假设模块已安装并重启过，`adb devices` 能看到设备。以下命令与手机端 `su` 配合使用：

```bash
# 运行时配置与 secret
adb push build/runtime.yaml /data/local/tmp/tm_runtime.yaml
adb push build/secret /data/local/tmp/tm_secret
adb shell 'su -c "mkdir -p /data/adb/tproxy_meta/profiles/main/workdir /data/adb/tproxy_meta/run /data/adb/tproxy_meta/geo"'
adb shell 'su -c "cp /data/local/tmp/tm_runtime.yaml /data/adb/tproxy_meta/profiles/main/runtime.yaml; cp /data/local/tmp/tm_secret /data/adb/tproxy_meta/secret; chmod 600 /data/adb/tproxy_meta/profiles/main/runtime.yaml /data/adb/tproxy_meta/secret; rm -f /data/local/tmp/tm_runtime.yaml /data/local/tmp/tm_secret"'

# 刷新订阅辅助脚本（可选）
adb push scripts/refresh_sub.sh /data/local/tmp/refresh_sub.sh
adb shell 'su -c "cp /data/local/tmp/refresh_sub.sh /data/adb/tproxy_meta/refresh_sub.sh; chmod 700 /data/adb/tproxy_meta/refresh_sub.sh; rm -f /data/local/tmp/refresh_sub.sh"'

# 状态配置：启用、全部应用接管
adb push config/state.conf.example /data/local/tmp/tm_state.conf
adb shell 'su -c "cp /data/local/tmp/tm_state.conf /data/adb/tproxy_meta/state.conf; chmod 644 /data/adb/tproxy_meta/state.conf; rm -f /data/local/tmp/tm_state.conf"'
```

#### geo 数据

模板规则里用了 `GEOIP,CN` 和 `GEOSITE,cn/private`。两种方式提供 geo 数据：

1. 手机已装 FlClash 时，直接从它的数据目录复制（最省事，本机实测路径）：

```bash
adb shell 'su -c "cp /data/user/0/com.follow.clash/files/GEOIP.metadb /data/adb/tproxy_meta/geo/geoip.metadb; cp /data/user/0/com.follow.clash/files/GEOSITE.dat /data/adb/tproxy_meta/geo/geosite.dat; chmod 644 /data/adb/tproxy_meta/geo/*"'
```

2. 缺少 geo 文件时 mihomo 首次启动会从 [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat/releases) 自动下载；在网络受限的手机上，建议先从电脑下载后 `adb push` 到 `/data/adb/tproxy_meta/geo/`，文件名分别为 `geoip.metadb`、`geosite.dat`。

模块 `lib.sh` 会自动把这些文件软链接到 `profiles/main/workdir/`。

#### 启动

```bash
adb shell 'su -c "sh /data/adb/modules/tproxy_meta/ctl.sh reload >/dev/null"'
adb shell 'su -c "sh /data/adb/modules/tproxy_meta/action.sh"'
```

应看到 `Runtime State: active`、`Mihomo PID: <非空>`。`state.conf` 中 `RESTORE_ON_BOOT=1`，以后重启自动恢复。

### 4. 验证

```bash
# 手机侧（无需 root，adb shell 是普通应用 uid，会走透明代理）
adb shell 'curl -sS -m 25 -o /dev/null -w "google=%{http_code} time=%{time_total}s\n" https://www.google.com/generate_204'
adb shell 'curl -sS -m 20 https://api.ipify.org; echo'
adb shell 'curl -sS -m 20 -o /dev/null -w "baidu=%{http_code} time=%{time_total}s\n" https://www.baidu.com/'

# root 侧状态
adb shell 'su -c "cat /data/adb/tproxy_meta/run/runtime.state; echo; ip -o link show up | grep -i -E \" tun|utun|wg|ppp\" || echo no-active-tunnel"'
```

正常表现：google=204、baidu=200 且明显更快、出口 IP 为机场节点 IP；没有活动的 tun/wg 接口。

## 日常使用

```sh
# 查看状态（不输出 API secret）
sh /data/adb/modules/tproxy_meta/action.sh

# 立即刷新机场节点（不重启内核、不断网）
sh /data/adb/tproxy_meta/refresh_sub.sh
# OK: subscription refreshed (HTTP 204)

# 停止 / 启动 / 重载
sh /data/adb/modules/tproxy_meta/ctl.sh stop >/dev/null
sh /data/adb/modules/tproxy_meta/ctl.sh start >/dev/null
sh /data/adb/modules/tproxy_meta/ctl.sh reload >/dev/null

# 应急停用：6 秒内撤掉全部透明代理规则，重启后保持停用
touch /data/adb/modules/tproxy_meta/disable
# 恢复
rm -f /data/adb/modules/tproxy_meta/disable
sh /data/adb/modules/tproxy_meta/ctl.sh start >/dev/null
```

日志：`/data/adb/tproxy_meta/run/daemon.log`、`mihomo.log`、`last_error`。

### 订阅更新

- `proxy-providers.ovo.interval: 86400`：每天自动重新拉取一次机场订阅。
- provider 节点缓存位于 `profiles/main/workdir/ovo_provider.yaml`，内含节点密码，权限 600，**同样不能提交或外传**。
- 开机优先用本地缓存启动，随后按计划后台刷新。
- 机场改名/增删节点后无需改配置：分组只引用稳定组名并通过 `use: [ovo]` 自动纳入 provider 节点；当前选中的节点若被删除，会回落到默认的 `♻️ 自动选择`。
- 机场更换订阅链接（token 重置）时：重新执行第 2、3 步渲染并覆盖 `runtime.yaml`，再 `ctl.sh reload`。

## 安全与隐私清单

- 订阅 URL 通常内嵌 token，等价于账号凭据；本仓库只保存 `__SUBSCRIPTION_URL__` 占位符。
- 下列文件/目录绝不进 git：`build/`、`runtime.yaml`、`secret`、`ovo_provider.yaml`、`ovo_url.txt`、从手机拉取的 `config.yaml` / `profiles/` / `database.sqlite*` / `FlutterSharedPreferences.xml`。`.gitignore` 已覆盖这些名称。
- `.gitignore` 只是防误提交，不是加密。推送前仍建议运行密钥扫描（例如 `gitleaks detect`）并人工检查 `git diff --cached`。
- 若订阅 token 曾出现在截图、日志、公开仓库或聊天记录中，去机场面板重置订阅 token，然后重新渲染部署。
- `render-config.py` 生成的 API secret 只用于本机 `127.0.0.1:19093` 控制接口；不要把 `ctl.sh status` 的完整 JSON 输出发给别人，它包含 secret。
- 本方案解决的是“系统 VPN 标记 / tun 网卡 / DNS 特征”这类 VPN 检测；root 本身是另一类检测面，需要 Shamiko、Zygisk 隐藏、Hide My Applist 等独立配置，本仓库不涉及。
- 不要再同时启动 FlClash 等基于 `VpnService` 的客户端；一旦它建立 VPN，系统会重新出现 VPN 网络与状态栏图标。

## 本仓库相对上游的改动

基座脚本来自 [IGNGserver/tproxy-meta](https://github.com/IGNGserver/tproxy-meta)（GPLv3，模块 `2.0.0`），保留其 TPROXY 规则、守护进程、按 gid 豁免与 `ctl.sh`。本仓库的改动：

1. `module/service.sh`：开机后关闭 Android 私人 DNS（`private_dns_mode=off`）并清空 `private_dns_specifier`，防止 opportunistic DoT 绕过 53 端口 DNS 劫持。
2. `module/service.sh`：启动前等待系统安装可用 IPv4 路由，避免开机时 Wi-Fi 尚未关联导致 mihomo 解析节点域名失败。
3. 运行配置改为 `proxy-providers` HTTP 直拉机场订阅、每天更新、自动排除伪节点；分组改为只用稳定组名 + `use`。
4. 新增模板渲染脚本、模块构建脚本、手动刷新脚本与本文档。

## 许可

GPLv3。见 `LICENSE`。mihomo 由其各自作者维护，遵循其自身许可证；构建脚本从官方 Release 下载并校验 SHA-256，不在仓库内分发二进制。
