# Deskflow 跨设备触控板手势桥接（Mac ↔ Y700 多指手势映射与开机自启）

使用 **Deskflow**（原 Synergy）在主机 Mac 与 Y700 五代 macOS 平板之间共享键鼠时，Deskflow 协议本身只转发指针移动、点击与滚动，不转发 macOS 原生三指/四指触控板手势。本目录提供一套微秒级原生 UDP 手势桥接方案 + 双端开机自启保活脚本，让 Mac 触控板光标移到 Y700 屏幕时直接操控平板的调度中心、切换桌面空间、启动台与显示桌面。

---

## 一、工作原理与支持手势

- **Mac 发送端（`Deskflow+.app` / `src/DeskflowPlus.swift`）**：
  - 常驻菜单栏（`LSUIElement`，图标 `hand.draw.fill`），直接监听苹果私有 `MultitouchSupport.framework` 触控板原始多指帧；
  - 默认开启「仅指针在平板时触发」（检测 Deskflow 接管时主屏光标隐藏 / 钉在边缘或中心），不与本机触控板手势打架；
  - 若 `Deskflow.app` 未启动会自动拉起；将识别到的手势通过低延迟 UDP 发往平板 `24801` 端口。
- **平板接收端（`gesture_receiver` / `src/gesture_receiver.swift`）**：
  - 监听 `UDP *:24801`，直接调用原生 `CoreDockSendNotification`（~50–180 µs 级响应）与 `CGEventPost`（切换空间），并内置 `ping` / `pong` 链路探活。

| Mac 触控板手势 | UDP 动作名 | Y700 平板响应 |
| --- | --- | --- |
| 三指 / 四指上滑 | `mission_control` | 调度中心（Mission Control） |
| 三指 / 四指下滑 | `app_expose` | 应用 Exposé |
| 三指 / 四指左滑 | `space_right` | 切换到右侧桌面空间（`Ctrl + →`） |
| 三指 / 四指右滑 | `space_left` | 切换到左侧桌面空间（`Ctrl + ←`） |
| 四指捏合 | `launchpad` | 打开/关闭启动台 |
| 四指张开 | `show_desktop` | 显示桌面 |

---

## 二、常见失效原因与双端自动化部署

> **常见失效原因**：平板端若已配好 `com.gesturebridge.receiver`，开机后手势仍无反应，通常是因为 **Mac 端重启后只自启了原版 `Deskflow.app`，没有自动拉起 `Deskflow+.app`**（或平板局域网 IP 变化）。

### 1. 平板端一键安装 + 无弹窗授权 + 开机自启
在 Y700 平板终端运行 [`install_tablet_receiver.sh`](./install_tablet_receiver.sh)：
```bash
chmod +x install_tablet_receiver.sh
sudo ./install_tablet_receiver.sh
```
自动完成编译 `~/gesture-bridge/gesture_receiver`、直写 `TCC.db` 辅助功能授权（规避 GUI 密码弹窗重启）、写入并加载 `~/Library/LaunchAgents/com.gesturebridge.receiver.plist`（`RunAtLoad + KeepAlive`）。

### 2. Mac 端一键安装 + 开机自启守护
在主机 Mac 终端运行 [`install_mac_sender.sh`](./install_mac_sender.sh)（可按需指定平板局域网 IP）：
```bash
chmod +x install_mac_sender.sh
./install_mac_sender.sh --target 192.168.0.102
```
自动编译安装 `/Applications/Deskflow+.app`，并注册 `~/Library/LaunchAgents/com.local.deskflow-plus.plist`（`RunAtLoad + KeepAlive`），重启 Mac 后自动静默拉起并在后台守护。

### 3. 一键探活测试（不触发桌面动作）
在 Mac 终端验证 UDP 链路是否通畅（正常应返回 `pong`）：
```bash
python3 -c 'import socket; s=socket.socket(2,2); s.settimeout(2); s.sendto(b"ping",("192.168.0.102",24801)); print(s.recvfrom(64))'
```
