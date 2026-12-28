# 解决网易 UU 远程开机闪退回安卓（纯主控模式 + 防复发适配）

适用设备：**联想拯救者 Y700 五代（`TB323FU` / `baldur`，高通 SM8850）**，原生运行 macOS 27.3（实测版本：网易 UU 远程 `4.53.1` / `uuyc_4.53.1.pkg`）。

---

## 一、问题现象

安装网易 UU 远程后，正常启动 macOS 时在尚未进入桌面的登录阶段直接异常重启；由于移植版采用 `tries=1` 单次启动防砖机制，启动中途重启后下一次引导会自动回退安卓，表现为「装了 UU 远程后切不回 macOS」。

同时，很多用户即使手动停用或删除了 `/Library/LaunchAgents/` 与 `/Library/LaunchDaemons/` 中的两个 UU 启动项，**只要再打开一次 UU 远程主程序，两个启动项又会被悄悄写回**，导致下一次重启再次复发。

---

## 二、实机解包与根因取证

通过对官方安装包 `uuyc_4.53.1.pkg` 解包及实机进程/二进制分析，完整还原了以下两条关键机制：

### 1. 开机登录前强行拉起图形与推流组件
UU 远程在系统目录安装了两个 `RunAtLoad = true` + `KeepAlive = true` 的常驻启动项：

1. **`/Library/LaunchAgents/com.netease.uuremote.agent.plist`**
   - 关键字段：`RunAtLoad = true`、`KeepAlive = true`、`ProcessType = Interactive`、`LimitLoadToSessionType = [LoginWindow, Aqua]`
   - 启动程序：`/Applications/UURemote.app/Contents/MacOS/UURemoteService -agent`（注册 `com.uuremote.agent.controlled` 与 `com.uuremote.agent.controller`）
   - 实机行为：`UURemoteService` 启动后即监听 `State:/Users/ConsoleUser`（`reconcileServerForConsoleUser`），并在默认 `setting.config`（`auto_launch: true`）下**即使 `controllable: false` 也会拉起 `/Applications/UURemote.app/Contents/Helpers/UURemoteServer`**（链接了 `AppKit`、`CoreGraphics`、`ScreenCaptureKit`、`Metal`、`VideoToolbox`、`CoreAudio`、`IOKit` 与 `libstreamer.dylib`）。
   - 在 Y700 移植版 macOS（`autoLoginUser = baldur`、`native-gop-display-builtin=1`、`acm_fastsim=1`）的 `LoginWindow` → 自动登录切换窗口期，登录前强行拉起交互式图形/采集代理并叠加 `KeepAlive = true` 守护，极易与移植版自动登录 / `WindowServer` 切换流程冲突触发重启；叠加 `tries=1` 即回退安卓。
2. **`/Library/LaunchDaemons/com.netease.uuremote.daemon.plist`**
   - 关键字段：`RunAtLoad = true`、`KeepAlive = true`
   - 启动程序：`/Applications/UURemote.app/Contents/MacOS/UURemoteDaemon -daemon`（以 `root` 运行，包含 `brightnessRecovery`、`UURemoteMicrophone.driver` / `restart-coreaudiod`、`directoryGuardian` 等后台模块）。

### 2. 为什么手动删/禁两个 plist 后仍会复发（隐藏 `setuid root` 自愈机制）
实机测试证实：将上述两个 plist 全部 `bootout` + `disable` + 删除后，只要以普通用户打开一次 `/Applications/UURemote.app`，**4 秒内两个系统 plist 会被无密码静默重新写回并拉起**。

根因在于主程序包内嵌了一个 **`setuid root`（`-rwsr-xr-x`）** 的 XPC 助手：
```text
-rwsr-xr-x  1 root  wheel  /Applications/UURemote.app/Contents/XPCServices/UURemoteHelper.xpc/Contents/MacOS/UURemoteHelper
```
每次打开 `UURemote.app`，都会触发 `UURemoteHelper` 内部的 `[GuardProcess]`，无需管理员弹窗即直接以 `root` 身份把 `Contents/Resources/` 内的两个 plist 拷回 `/Library/LaunchAgents/` 与 `/Library/LaunchDaemons/`，并执行 `launchctl enable` + `bootstrap`。

---

## 三、解决方案：零开机自启的「纯主控模式」

实机验证确认：**作为纯主控端远程控制其他电脑时，`UURemote.app` 并不依赖 `UURemoteService`、`UURemoteDaemon` 或 `UURemoteServer`**。

本目录提供一键脚本 [`uu_pure_controller.sh`](./uu_pure_controller.sh)，精准执行以下无损改造（**不触碰 Clash / TUN 或任何其他系统启动项**）：

1. **备份原 plist** 至 `~/Backups/uuremote-orig/`；
2. **剥离 `UURemoteHelper` 的 `setuid` 位（`chmod u-s`）**：
   - 彻底阻断打开 `UURemote.app` 时静默以 `root` 写回系统启动项；
   - 仅改 UNIX 文件权限位，**不修改二进制内容**，实测 `codesign --verify --deep --strict /Applications/UURemote.app` 完整通过，且不会触发会引起 Y700 硬重启的 GUI 管理员密码弹窗；
3. **`bootout` + `disable` + 移除** `com.netease.uuremote.agent.plist` 与 `com.netease.uuremote.daemon.plist`，并终止后台常驻的 `UURemoteService` / `UURemoteDaemon` / `UURemoteServer`；
4. 将 `/Users/Shared/UURemote/Shared/pub/setting.config` 中的 `auto_launch` 与 `controllable` 均设为 `false`。

---

## 四、使用方法

```bash
chmod +x uu_pure_controller.sh

# 1) 切换为纯主控模式 + 启用防复发保护
sudo ./uu_pure_controller.sh apply

# 2) 随时巡检状态（确认无 setuid、无系统 plist、无后台常驻）
./uu_pure_controller.sh status

# 3) 如需恢复原版完整后台服务（一键回滚）
sudo ./uu_pure_controller.sh restore
```

> **升级提示**：如果后续在 UU 远程内执行了版本更新或重新运行了官方 `.pkg` 安装包，安装器会重新覆盖 `UURemote.app` 并恢复 `setuid` 与两个系统 plist；升级完成后请**在重启平板前**再执行一次 `sudo ./uu_pure_controller.sh apply`。

---

## 五、实机验证结果

- **代码签名**：`codesign --verify --deep --strict /Applications/UURemote.app` 通过；
- **防复发实测**：多次打开 `/Applications/UURemote.app` 后，`/Library/LaunchAgents/com.netease.uuremote.agent.plist` 与 `/Library/LaunchDaemons/com.netease.uuremote.daemon.plist` 均未再生成，`launchctl print-disabled` 保持 `disabled`，且未弹出管理员密码确认框；
- **主控实测**：在无 `UURemoteService` / `UURemoteDaemon` / `UURemoteServer` 后台进程的状态下，实机登录并作为纯主控远程连接被控电脑画面与操控正常；关闭主程序后无后台常驻进程残留；
- **共存验证**：全程保留 Clash / TUN 服务配置，未作任何改动。
