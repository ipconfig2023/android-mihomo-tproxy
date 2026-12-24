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
- `service.sh` 在开机后执行 `settings put global private_dns_mode off` 并清空 `private_dns_specifier`，强制关闭 Android 私人 DNS（opportunistic DoT），避免它绕过 53 端口劫持。该行为属于 DNS 防泄漏措施，不会把其它 App 标记为代理。
- mihomo 自身以 gid `23333` 运行并被 iptables 整组豁免；它访问节点、DoH、订阅链接的流量不会回环到 TPROXY。

## 订阅节点池与自动选择

`proxy-providers` 可配置多个机场订阅。每个 provider：

- `type: http`、`interval: 86400`：每天重新拉取节点；
- `proxy: DIRECT`：拉订阅本身直连，避免依赖尚未选出的代理节点；
- `path: ./<name>_provider.yaml`：缓存到 profile 的 workdir；
- `header.User-Agent: clash.meta/1.19.35`：让机场返回 Clash YAML；
- `health-check`：每 300 秒测 `https://www.gstatic.com/generate_204`；
- `exclude-filter`：剔除「剩余流量 / 到期 / 重置 / 海外用户 / 纯IPV6」等伪节点。

本机实测同时接入两个订阅：一个提供 16 个有效节点，另一个原始 43 条剔除 2 条提示后提供 41 个，共 57 个节点。所有组的 `use` 同时引用两个 provider；节点改名、增删后分组无需修改。

### 为什么主选择指向 `♻️ 自动选择`

`select` 类型是手动固定的：如果 `🔰 节点选择` 手工固定到某个节点，该节点挂了之后它会一直停在那里。把它改成：

```text
🔰 节点选择 = ♻️ 自动选择
```

`♻️ 自动选择` 是 `url-test` 组：每 300 秒用 HTTPS 健康检查测所有 provider 节点，选择延迟最低的存活节点。主选择持久化的是“自动选择组”这个名字，因此：

- 正常时使用最低延迟节点（实测曾在两个机场之间自动落到香港/日本节点）；
- 某节点失效后，下一轮健康检查自动换到其它存活节点；
- 订阅每天更新后，新节点自动进入测速池；
- 某个机场整体不可用时，另一机场节点仍在池内。

自动选择成员的判定不依赖某个固定地区；如果需要指定地区，可把 `🔰 节点选择` 切换为具体节点，但会失去自动故障切换。

### 手动刷新订阅

```sh
# 刷新全部已配置 provider（默认 ovo mj）
su -c 'sh /data/adb/tproxy_meta/refresh_sub.sh'

# 只刷新其中一个
su -c 'sh /data/adb/tproxy_meta/refresh_sub.sh ovo'
su -c 'sh /data/adb/tproxy_meta/refresh_sub.sh mj'
```

若某次刷新失败（例如机场临时返回 503），mihomo 会保留该 provider 上一次缓存的节点列表，其它 provider 不受影响；后续周期会再尝试。

## 设备端文件

| 路径 | 作用 | 敏感级别 |
|---|---|---|
| `/data/adb/tproxy_meta/profiles/main/runtime.yaml` | mihomo 运行配置，含订阅 URL、节点/规则、API secret | 高，600 |
| `/data/adb/tproxy_meta/secret` | 本机 API secret | 高，600 |
| `/data/adb/tproxy_meta/profiles/main/workdir/*_provider.yaml` | 订阅节点缓存，含节点凭据 | 高，600 |
| `/data/adb/tproxy_meta/whitelist.conf` | 应用白名单（安装 App 清单） | 隐私，600 |
| `/data/adb/tproxy_meta/state.conf` | 模式开关 | 低 |
| `/data/adb/tproxy_meta/run/mihomo.log` | 日志，可能含目标域名 | 中 |
