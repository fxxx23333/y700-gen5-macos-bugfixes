# 跨设备无损剪贴板桥接（Mac ↔ Y700 原始格式与文件直传 + AES-256-GCM）

在无硬件 SEP（`acm_fastsim=1`）的移植 macOS 平板上，Apple 原生通用剪贴板（Universal Clipboard）、接力（Handoff）与通用控制（Universal Control）受限于 Apple IDS 服务端设备注册（`VEN-PROD 6001` / 缺出厂 BAA `UCRT` 硬件证明），在一加 Pad 2 Pro（`yzddmr6/onepluspad-2pro-macos#501`）、OPPO Pad Mini 与 Y700 五代三条线上均无法使用。

本工具 `clip_bridge` 提供一套**零第三方依赖、纯原生 Swift（`AppKit` + `CryptoKit`）**的局域网双向无损剪贴板桥接方案：编译后仅 **147 KB**，空闲时 **0 网络发包**（不唤醒 WCN7860 射频）。

---

## 一、核心特性

1. **100% 无损原始格式镜像（`kind=3`）**
   - 不做转码、重编码或格式增删，直接按原样序列化 `NSPasteboard.pasteboardItems` 的**全部 UTI 类型与原始字节**（`public.png`、`public.tiff`、`public.jpeg`、`public.heic`、`com.compuserve.gif`、`public.html`、`public.rtf`、`public.utf8-plain-text` 等），在对端原封不动还原。
2. **访达（Finder）文件无损直传（`kind=4`）**
   - 解决在访达 `Cmd+C` 复制图片/文件时剪贴板只有 `file:///.file/id=...` 路径引用和文件名文字（粘贴只出 `aaa.jpeg`）的问题；
   - 自动解析 `/.file/id=...` 为真实 POSIX 路径，读取**原文件名与原始字节**（默认上限 **64 MB**，支持多选），对端落盘至 `~/Library/Caches/clip-bridge/incoming/<原文件名>` 并写入真实本地 `NSURL`，**不改变原文件格式与内容**。
3. **单条双向加密 TCP 长连接**
   - 使用 `CryptoKit` 的 **AES-256-GCM** 预共享密钥（PSK）端到端加密认证；
   - 由 **Mac 主动连向平板服务端**，规避 macOS 27 对未签名 CLI 进程出站局域网连接的 `EHOSTUNREACH (errno=65)` 拦截；
   - 空闲时不发心跳包，WCN7860 可保持低功耗状态；仅在 `NSPasteboard.general.changeCount` 变化时按需发送，并用 SHA-256 防止回环。

---

## 二、部署步骤

### 1. Y700 平板端（服务端）

```bash
chmod +x install_tablet_server.sh
./install_tablet_server.sh
```

脚本会编译 `~/clip-bridge/clip_bridge`，在 `~/.config/clip-bridge/psk` 生成 32 字节随机密钥（`chmod 600`），并注册 `~/Library/LaunchAgents/com.baldur.clip-bridge.server.plist` 开机自启。

### 2. Mac 端（客户端）

先把平板的 `~/.config/clip-bridge/psk` 同步到 Mac 的 `~/.config/clip-bridge/psk`（保持 `chmod 600`），然后执行：

```bash
chmod +x install_mac_client.sh
./install_mac_client.sh --peer <Y700局域网IP>
```

---

## 三、Y700 实机功耗与资源实测（`TB-323FU` / macOS 27.3）

测量条件：插电旁路供电（`BatteryPower ≈ 0`），通过 `ioreg -rn AppleSmartBattery` 每 2 秒读取 `PowerTelemetryData.SystemLoad`。

| 场景 / 进程 | 整机 `SystemLoad` 中位数 | 自身 CPU 时间增量 | 内存（RSS） |
| :--- | :---: | :---: | :---: |
| 基线（未启动，12s） | **4.26 W** | — | — |
| `clip_bridge` 空闲（20s） | **4.34 W**（`Δ ≈ +0.07 W`，在噪声内） | **+0.02 s / 20 s（单核 ~0.10%）** | **5.5 MB** |
| `clip_bridge` 高频压测（20 次/10s） | **5.03 W** | **+0.03 s / 10 s** | **5.6 MB** |
| 对比：`Deskflow` + `deskflow-core` | （基线内） | 合计 ~0.20% | **129.3 MB** |
| 对比：`gesture_receiver` | （基线内） | 0.00 s | **5.0 MB** |

### 实测验证项
- 双向纯文本、UTF-8 中文实时同步通过；
- 截图 / 多 UTI 剪贴板（`public.png` + `public.tiff` + `public.html` + `public.utf8-plain-text`）字节级无损镜像通过（含 3.8 MB 截图）；
- 访达 `file-url` 复制 `aaa.jpeg`（5,574 B）实测对端落盘后 **SHA-256 完全一致**。

---

## 四、运维与卸载

```bash
# 查看实时收发日志
tail -f /tmp/clip-bridge.log

# 卸载平板服务端
launchctl bootout "gui/$(id -u)/com.baldur.clip-bridge.server"
rm -f ~/Library/LaunchAgents/com.baldur.clip-bridge.server.plist

# 卸载 Mac 客户端
launchctl bootout "gui/$(id -u)/com.baldur.clip-bridge.client"
rm -f ~/Library/LaunchAgents/com.baldur.clip-bridge.client.plist
```
