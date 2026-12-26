# 解决 Y700 五代刷 macOS 后 Wi-Fi 速度极慢 / 断流（由 `awdl0` 100% 占空比死循环导致）

适用设备：**联想拯救者 Y700 五代（`TB323FU` / `baldur`，高通 SM8850 + WCN7860）**，原生运行 macOS 27.3（`MiaM1ku/Y700-5th-Gen-macOS` `v0.2.7` / `v0.2.8` 及同内核版本）。

本目录提供**两套并行的用户态修复脚本（二选一安装，互切时自动停用另一套）**：
- **方案一 [`fix_wifi_awdl.sh`](./fix_wifi_awdl.sh)**：彻底关停 `awdl0` + 关闭 Wi-Fi 省电（极致稳妥满速，原生 AirDrop 默认停用、按需手动放行）。
- **方案二 [`fix_wifi_awdl_smart.sh`](./fix_wifi_awdl_smart.sh)**：参考 [`juniorWee/y700-gen5-macos`](https://github.com/juniorWee/y700-gen5-macos) 驱动补丁思路的**动态共存版**（`en0` 上网流量最高优先级，保留原生 AirDrop，检测到真实传输连接自动放行，**传完 6 秒后自动回退**）。

---

## 一、前因后果（问题现象与实机根因）

### 1. 问题现象
- 平板已正常连上 Wi-Fi，路由器/热点网关 `ping` 延迟正常（约 5 ms，0% 丢包），DNS 解析也正常（约 3 ms）；
- 但打开网页、访问 HTTPS 或下载文件时速度极慢甚至直接超时卡死（实测 `0 B/s`）；
- 即使单独执行 `sudo sysctl -w machdep.sm8750_wifi_ps=0` 关闭 Wi-Fi 省电，网速依然没有任何好转。

### 2. 底层根因（实机 `dmesg` 定位）
在平板 macOS 终端抓取内核 `dmesg` 日志后，发现隔空投送虚拟接口 `awdl0`（`Sm8750AirLink`）在被访达或系统服务唤醒后，会卡死在 **100% 占空比死循环** 中且长期无任何收发包：

```text
com.apple.wifi.awdl0: LQM-WiFi:AWDL State #16 Data(5)  DutyCycle 100  StateDuration 99.236s
com.apple.wifi.awdl0: LQM-WiFi:AWDL Active Time 6000ms(100%) 6.000s
com.apple.p2p.awdl0: AWDLStateDump AWDL on for more than 30 seconds with no TX or RX
```

由于高通 WCN7860 的正常上网接口 `en0` 与虚拟点对点接口 `awdl0` 共享同一套射频信道与时间片：
1. **`awdl0` 100% 占空比空转**：几乎吃光了全部无线射频空口时间，导致 `en0` 的 TCP/TLS 数据包大量被饿死或严重超时；
2. **默认开启 Wi-Fi 省电（`machdep.sm8750_wifi_ps=1`）**：空口本就紧张时，省电休眠会进一步放大延迟与丢包。

并且即使手动执行一次 `sudo ifconfig awdl0 down`，只要打开访达、睡眠唤醒或重连 Wi-Fi，macOS 的 `sharingd` / `airportd` 又会自动把 `awdl0` 重新拉起，导致问题复发。

---

## 二、两套并行修复方案与原作者思路说明

### 方案一：[`fix_wifi_awdl.sh`](./fix_wifi_awdl.sh)（彻底关停 `awdl0` · 极致稳妥版）

在 macOS 中安装极轻量的系统级 `LaunchDaemon`：
- 安装路径：
  - 脚本：`/usr/local/sbin/baldur-wifi-fix.sh`
  - 服务：`/Library/LaunchDaemons/local.baldur.wifi-fix.plist`
- 运行逻辑（每 3 秒轻量检查一次，几乎 0% CPU 占用）：
  1. 自动保持 `machdep.sm8750_wifi_ps=0`（持久化关闭 Wi-Fi 省电模式）；
  2. 若检测到 `awdl0` 被系统重新拉起为 `UP`（且不存在 `/tmp/allow_awdl` 临时放行标记），立即执行 `ifconfig awdl0 down`，彻底杜绝 `awdl0` 抢占射频。

#### 实机修复前后对比（同一 iPhone 个人热点下实测）

| 测速项目 | 修复前（`awdl0` 100% 占空比） | 修复后（`awdl0` 关闭 + `wifi_ps=0`） |
| --- | --- | --- |
| 阿里云镜像（19.3 MB 文件） | `0 B/s`（超时失败） | **7.83 – 9.37 MB/s**（约 63–75 Mbps，2.1 秒下完） |
| Cloudflare（10 MB 文件） | `0 B/s`（超时失败） | **4.30 MB/s**（约 34.4 Mbps，2.3 秒下完） |
| IPv6 HTTPS 建连 | 5 秒超时 | **68 ms 正常响应** |

---

### 方案二：[`fix_wifi_awdl_smart.sh`](./fix_wifi_awdl_smart.sh)（`en0` 优先 + AirDrop 动态共存版）

> **致谢与原作者思路声明**
>
> 方案二的设计思路参考自社区开发者 **[`juniorWee/y700-gen5-macos`](https://github.com/juniorWee/y700-gen5-macos)** 的 Wi-Fi / AWDL 驱动补丁：
> - 核心补丁：[`src/UniXNU-baldur/package/BaldurWifi/core/0001-awdl-station-first.patch`](https://github.com/juniorWee/y700-gen5-macos/blob/main/src/UniXNU-baldur/package/BaldurWifi/core/0001-awdl-station-first.patch)（由 `juniorWee` 基于上游 `UniXNU Ath12kWifi` 提交 `40fce605bbf0` by `rpone` 改写适配）
> - 关联补丁与文档：[`core/0003-awdl-faster-transfer.patch`](https://github.com/juniorWee/y700-gen5-macos/blob/main/src/UniXNU-baldur/package/BaldurWifi/core/0003-awdl-faster-transfer.patch)、[`docs/baldur-wifi.md`](https://github.com/juniorWee/y700-gen5-macos/blob/main/docs/baldur-wifi.md)

#### 1. 原作者驱动补丁的核心思想（内核层 `ath12k` ROC 调度）
在 `juniorWee/y700-gen5-macos`（`BaldurWifi` + Linux `ath12k` 驱动栈）中，作者在内核 `nw_awdl_bridge.c` 中实现了精细的 **`en0` 优先共存策略**：
- **上网流量最高优先级（Station-First）**：当 `awdl0` 仅在后台扫描/发现周边设备且 `en0` 有网络流量时，大幅拉长 AWDL 离信道（`remain-on-channel` / ROC）间隔——普通上网/串流 ≥ `0.96 s`（`1000 ms`），持续大文件下载时退避至 **`8 s`**（为 `en0` 保留 >99.1% 的空口时间，避免 TCP 拥塞窗口崩塌）；
- **精准识别真实 AirDrop 会话（`awdl_is_session_packet`）**：仅将 `awdl0` 上的**单播 IPv6 TCP** 或**非 mDNS（端口 ≠ 5353）的单播 UDP** 视作真实 AirDrop 传输连接，过滤掉组播、邻居发现（NDP）、mDNS 和后台 Action 发现帧；
- **动态切回 96 ms + 6 秒自动回退**：检测到真实 AirDrop 传输连接时，离信道间隔立即动态切回 **`96 ms`**（配合 `baldur-awdl-xfer=1/2` 可进一步提速至 `48 / 32 ms`）；最后一次连接收发包 **`6 秒`**（`NW_AWDL_SESSION_HOLD_MS = 6000 ms`）后自动回退回 `en0` 优先模式。

#### 2. 本脚本的用户态适配实现（无需重编内核）
> **架构差异说明（重要）**：`MiaM1ku/Y700-5th-Gen-macOS` 镜像内置的是 `Sm8750Wifi` + `Sm8750AirLink` 驱动（`awdl0` 以常驻第二 WMI `VDEV 1` 挂载，未向用户态暴露 `96 ms` 级硬件 ROC 间隔 `sysctl`）。因此，**用户态脚本无法在不重编内核的情况下直接设置 `96 ms` 硬件离信道周期**。

[`fix_wifi_awdl_smart.sh`](./fix_wifi_awdl_smart.sh) 在不替换内核的前提下，将上述状态机完整迁移为 macOS 用户态守护进程：
- 安装路径：
  - 脚本：`/usr/local/sbin/baldur-wifi-awdl-smart.sh`
  - 服务：`/Library/LaunchDaemons/local.baldur.wifi-awdl-smart.plist`
  - 运行快照与日志：`/var/run/baldur-wifi-awdl-smart.state`、`/var/log/baldur-wifi-awdl-smart.log`
- 三态动态调度机：
  1. **`STA_PRIORITY`（默认常态：`en0` 最高优先级）**：持续保持 `machdep.sm8750_wifi_ps=0` 与 `awdl0 DOWN`，`en0` 独享 100% 无线空口；通过 `netstat -I en0 -b -n` 实时区分 `en0` 空闲、普通浏览（≥ 8 KB/s）与大文件高速下载（≥ 256 KB/s，带 8 秒状态保持防止误判）。
  2. **`AIRDROP_DISCOVERY`（有界发现窗口 + 退避冷却）**：
     - 当 `sharingd` 因蓝牙 BLE 隔空投送广播拉起 `awdl0` 时，若当前不在高速下载且不在冷却期，给予短时发现窗口（空闲 12 秒 / 轻度上网 4 秒），让附近设备完成发现与点击确认；
     - 若检测到用户在 macOS 打开了「共享 → 隔空投送」（`com.apple.share.AirDrop`）或手动执行 `sudo ./fix_wifi_awdl_smart.sh airdrop`，立即绕过下载抑制与冷却期放行发现；
     - 若发现窗口结束仍无真实传输（如访达后台误唤醒），自动关停 `awdl0` 并进入递增退避冷却（`15s → 30s → 60s`），彻底避免访达死循环反复拉起 `awdl0` 拖垮网速。
  3. **`AIRDROP_SESSION`（真实传输放行 + 传完 6 秒自动回退）**：
     - 参照 `awdl_is_session_packet()` 语义，同时监测：
       - `netstat -an -f inet6` 中 `%awdl0` 的活跃单播 TCP 连接（排除 `LISTEN`/`TIME_WAIT`/`CLOSED`）与非 mDNS（≠ `5353`）单播 UDP 连接；
       - `netstat -I awdl0 -b -n` 数据吞吐（≥ 12 KB/s）与 `ioreg` 中 `Sm8750AirLinkDatapath` 的 `tx`/`rx` 数据帧速率（≥ 16 帧/秒，兼容 macOS Skywalk 用户态流）；
     - 只要处于真实传输中，持续保持 `awdl0 UP` 不中断；**最后一次会话活跃结束 6 秒（`SESSION_HOLD_SEC=6`）后自动切回 `STA_PRIORITY` 并关闭 `awdl0`**，瞬时恢复 `en0` 满速。

---

## 三、两套脚本方案的优缺利弊对比与选型建议

| 对比维度 | 方案一：`fix_wifi_awdl.sh`<br>（彻底关停 `awdl0`） | 方案二：`fix_wifi_awdl_smart.sh`<br>（`en0` 优先 + AirDrop 动态共存） | 参考：`juniorWee` 原生驱动补丁<br>（需使用对应内核 / 源码重编） |
| --- | --- | --- | --- |
| **实现层级** | 用户态 `LaunchDaemon`（粗粒度常关） | 用户态 `LaunchDaemon`（三态动态开关） | 内核态 `ath12k` 驱动（毫秒级 ROC 调度） |
| **Wi-Fi 稳定性与网速** | ⭐⭐⭐⭐⭐ **极致稳定**，`awdl0` 永不抢空口，延迟与吞吐波动最小 | ⭐⭐⭐⭐ **日常与下载满速**；仅在无冷却的后台误唤醒窗口内可能有几秒短暂波动，冷却触发后即恢复满速 | ⭐⭐⭐⭐⭐ **最优**，无需开关网卡，下载时保留 >99.1% 空口 |
| **原生 AirDrop 体验** | ❌ 默认彻底不可用（需手动 `touch /tmp/allow_awdl` 临时开启，用完手动删） | ✅ **免卸载保留 AirDrop**：发文件自动识别、空闲收文件自动放行，**传完 6 秒自动回退** | ✅ **原生无缝可用**，传输时自动切 96 ms（或 48/32 ms），传完 6 秒回退 |
| **高速下载时收 AirDrop** | 需手动临时放行 | 为保下载不掉速，后台被动接收默认被抑制；可随时执行 `sudo ./fix_wifi_awdl_smart.sh airdrop` 一键开窗 | 自动兼容（检测到单播传输即切 96 ms） |
| **后台资源开销与复杂度** | 极简（~10 行循环，每 3 秒执行 1 次 `sysctl`/`ifconfig`，几乎 0 开销） | 较轻量（空闲每 2 秒仅读 `en0` 字节数；仅在 `awdl0` 拉起时每 1 秒做 `netstat`/`ioreg` 检测） | 内核收发路径零额外进程开销 |
| **已知局限 / 缺点** | 1. 牺牲原生 AirDrop / 连续互通<br>2. 每次临时用 AirDrop 都要敲两条命令 | 1. 受限于 `Sm8750Wifi` 未开放 ROC 接口，只能按秒级 `up/down` 粗粒度调度，不如内核 96 ms 丝滑<br>2. 刚触发防抖冷却（15–60s）时，另一台设备主动搜平板可能需要等冷却结束或手动点一次共享/命令<br>3. AirDrop 传输进行期间，因单射频共享，`en0` 网速仍会明显下降（传完 6 秒即自动恢复） | 需要整套更换内核/驱动栈，不能直接作为单脚本套用在 `MiaM1ku` 现成预编译镜像上 |

### 选型建议
- **优先选方案一（[`fix_wifi_awdl.sh`](./fix_wifi_awdl.sh)）**：
  - 你追求 **100% 极致稳定的 Wi-Fi 吞吐与低延迟**（游戏、远程桌面、SSH、大流量下载），且平时本来就用 **LocalSend** / 微信 / SMB 传文件，不在意原生 AirDrop（注：上游移植版原生 AirDrop 本身常需「所有人 + 6 位验证码」，部分环境还要求退出 Apple ID）。
- **优先选方案二（[`fix_wifi_awdl_smart.sh`](./fix_wifi_awdl_smart.sh)）**：
  - 你希望在 `MiaM1ku` 预编译镜像上**不干掉原生 AirDrop**，平时上网依然以 `en0` 为最高优先级，偶尔用 iPhone/Mac 隔空投送文件时能自动放行并在**传完 6 秒后自动收回 `awdl0`**。
- **共同说明（两套方案均适用）**：
  - 两者都会持久化设置 `machdep.sm8750_wifi_ps=0`，亮屏待机 Wi-Fi 功耗会略微增加，换来更低的延迟与更稳的吞吐；
  - 两者均**不影响**正常 2.4G/5G Wi-Fi、IPv4/IPv6、普通蓝牙键鼠/耳机及开机自动回连（开机约 15–20 秒回连属 WCN7860 冷启动固件加载与扫描耗时，与脚本无关）；
  - **两套方案切勿同时运行**：安装其中任意一套脚本时，会自动检测并卸载另一套守护服务，直接运行 `install` 即可无缝切换。

---

## 四、使用方法

在平板的 macOS **终端（Terminal）** 中进入本文件夹执行（输入平板 macOS 登录密码，默认镜像密码通常为 `baldur`）。

### 方案一用法：[`fix_wifi_awdl.sh`](./fix_wifi_awdl.sh)（彻底关停版）

1. **一键安装并立即生效（重启后自动保持）**：
   ```bash
   chmod +x fix_wifi_awdl.sh
   sudo ./fix_wifi_awdl.sh install
   ```
2. **查看运行状态**：
   ```bash
   sudo ./fix_wifi_awdl.sh status
   ```
   正常输出应显示：`local.baldur.wifi-fix` 为 `running`、`machdep.sm8750_wifi_ps: 0`，且 `awdl0` 不含 `<UP,` 标志。
3. **临时启用隔空投送（不卸载脚本）**：
   ```bash
   touch /tmp/allow_awdl && sudo ifconfig awdl0 up
   ```
   用完后恢复满速网络（或重启自动恢复）：
   ```bash
   rm -f /tmp/allow_awdl
   ```
4. **一键彻底卸载并恢复系统默认状态**：
   ```bash
   sudo ./fix_wifi_awdl.sh uninstall
   ```

---

### 方案二用法：[`fix_wifi_awdl_smart.sh`](./fix_wifi_awdl_smart.sh)（动态共存版）

1. **一键安装并立即生效（若已装方案一会自动平滑切换）**：
   ```bash
   chmod +x fix_wifi_awdl_smart.sh
   sudo ./fix_wifi_awdl_smart.sh install
   ```
2. **查看动态调度器状态与最近日志**：
   ```bash
   sudo ./fix_wifi_awdl_smart.sh status
   ```
   正常常态输出应显示：`local.baldur.wifi-awdl-smart` 为 `running`、状态快照为 `state=STA_PRIORITY awdl=DOWN wifi_ps=0`，并附带最近 8 条状态切换日志。
3. **日常使用 AirDrop**：
   - **平板发文件**：直接在访达右键「共享 → 隔空投送」，守护进程会自动检测到 AirDrop 共享界面并拉起 `awdl0`，传输完成后 **6 秒自动回退**为 `STA_PRIORITY`。
   - **平板收文件（空闲/轻度上网）**：iPhone/Mac 打开隔空投送通过蓝牙唤醒平板 `awdl0` 时会自动进入发现窗口；开始传输后保持畅通，**传完 6 秒自动回退**。
   - **高速下载期间临时收发 AirDrop（手动一键开窗）**：
     ```bash
     sudo ./fix_wifi_awdl_smart.sh airdrop 30
     ```
     开启 30 秒发现窗口（可自定义 5–600 秒）；期间只要建立真实 AirDrop 传输就会自动无限续期，直到传输结束 **6 秒后自动回退**。
   - 如需临时常开 `awdl0` 调试，也同样兼容 `/tmp/allow_awdl`（创建即常开，删除即恢复动态调度）。
4. **一键彻底卸载并恢复系统默认状态**：
   ```bash
   sudo ./fix_wifi_awdl_smart.sh uninstall
   ```
   卸载后会停止并清理守护进程、脚本、状态快照与日志文件，重新拉起 `awdl0` 并恢复 `machdep.sm8750_wifi_ps=1`。
