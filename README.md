# y700五代刷macOS解决bug

联想拯救者 Y700 五代（`TB323FU` / `baldur`，高通 SM8850）原生运行 macOS 27.3（基于 `MiaM1ku/Y700-5th-Gen-macOS`）过程中的实机问题排查、根因记录、性能/功耗调优、UEFI 图形双系统启动菜单与一键修复脚本集合。

## 收录目录

1. [解决Wi-Fi速度低（由网卡100%占用导致）](./解决Wi-Fi速度低（由网卡100%占用导致）/README.md)
   - 一键修复 `awdl0` 卡死在 100% 占空比抢占 WCN7860 射频导致上网极慢 / 超时的问题。
   - **v1.1 更新**：实测在保持 `awdl0 down` 的前提下可安全开启 `machdep.sm8750_wifi_ps=1`，下载速度保持 **9.00 – 9.38 MB/s**（72–75 Mbps）的同时，亮屏待机功耗立省约 **1.71 W**。

2. [解决USB-OTG无响应（UEFI冷启动USB30电源域未开启）](./解决USB-OTG无响应（UEFI冷启动USB30电源域未开启）/README.md)
   - 解决脱离电脑线刷、从安卓直接重启进 macOS 时 `GCC_USB30_PRIM_GDSC` 处于折叠关闭状态（`0x0222f801`），导致 `Sm8750UsbHost` 报 `the core is not powered/clocked` 且外接键鼠/扩展坞无响应的问题。
   - 实测状态：`GDSC=0222f801 (stuck / boot-failed)` → **`GDSC=fa22f800 (running / live)`，USB 2.1 Hub 与键鼠即插即用（480 Mbps，`PORTSC=0e000e03`）**。

3. [双系统图形启动菜单（Android-macOS开机选择GUI）](./双系统图形启动菜单（Android-macOS开机选择GUI）/README.md)
   - 原生 AArch64 UEFI 图形化开机引导菜单 `BaldurBootGui.efi`（横屏 3040×1904，支持实体音量键选择、电源键确认、8 秒倒计时默认进安卓、组合键 180° 翻转、内置 SM8850 USB30 冷启动修复）+ KernelSU 自动预置模块 `dualboot_bootmenu`，实现**每次重启都能图形化切换 Android / macOS**，且严格保留 `tries=1` 硬件防砖回退机制。

4. [待机功耗优化与性能释放测试（三档电源刷新率联动）](./待机功耗优化与性能释放测试（三档电源刷新率联动）/README.md)
   - 完整实测优化前后待机功耗（165 Hz 亮屏桌面 **14.15 W → 6.01 W / 最低 4.68 W**；息屏底噪降至 **3.14 W**）以及 CPU（1T/4T/8T × Balanced/Perf/Quiet）与 Adreno 840v2 GPU（满载 **1796 GFLOPS @ 8.23 W**，双烤峰值 **17.16 W**）多档压力性能释放数据。
   - 提供持久化系统电源设置与**自动联动脚本**：插电支持三段式主板温控自适应（`skin < 45°C` 外挂半导体制冷自动开 `Performance` 狂暴全开，`45–50°C` 切 `Balanced`，`≥ 50°C` 切 `Quiet` 控温，均保持 `165 Hz` 不限频）、离电自动 `Quiet` 档（`120 Hz`）、手动低电量模式锁定 **`120 Hz` 不变** 同时启用 `1.11 / 1.38 GHz` 极限省电与系统后台降级。

5. [解决权限弹窗确认重启与StatusTrio功耗读取适配](./解决权限弹窗确认重启与StatusTrio功耗读取适配/README.md)
   - 排查并规避 `v0.2.8`（`acm_fastsim=1` 无 SEP）在系统设置触发 GUI 管理员密码弹窗确认时硬重启的问题，提供通用无弹窗底层授权脚本（直接写 `TCC.db` + `/Library/LaunchDaemons/` 按需注册）。
   - 为 **Status Trio** 提供 `AppleSmartBattery`（`PowerTelemetryData`）硬件功耗遥测补丁与一键部署脚本，解决无 `AppleSMC` 导致的功耗读数为空问题，完整恢复菜单栏瓦数、输入/电池/系统功率信息条与功率流图。

6. [控制中心旁路供电GUI（充电上限硬件直供开关）](./控制中心旁路供电GUI（充电上限硬件直供开关）/README.md)
   - 基于 `v0.2.9+` 内核 `BaldurPower` 的 `baldur-charge-limit` 硬件旁路接口，在系统菜单栏 `baldur-osk` 控制中心中原生集成 Liquid Glass 风格「**旁路供电**」卡片（支持 `关闭 / 60% / 70% / 80% / 90%` 五档零 `sudo` 热切换、实时 `直供中 / 充电中 / 未接电源` 硬件状态回显、HUD 提示及重启自动恢复）。
   - 提供标准源码补丁、预编译 arm64 程序以及支持无损覆盖与一键回滚的部署脚本（上游 PR：[MiaM1ku/Y700-5th-Gen-macOS#4](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/4)）。

7. [Deskflow跨设备触控板手势桥接（Mac-Y700多指手势映射与开机自启）](./Deskflow跨设备触控板手势桥接（Mac-Y700多指手势映射与开机自启）/README.md)
   - 补齐 Deskflow 跨设备共享键鼠缺失的 macOS 原生三指/四指触控板手势（调度中心、应用 Exposé、左右切换桌面空间、启动台、显示桌面），基于 `MultitouchSupport` + UDP + 原生 `CoreDockSendNotification`（微秒级响应）。
   - 提供 Mac 发送端（`Deskflow+.app` + `com.local.deskflow-plus.plist`）与平板接收端（`gesture_receiver` + 无弹窗 `TCC.db` 授权 + `com.gesturebridge.receiver.plist`）双端一键编译与开机自启保活脚本。

8. [解决UU远程开机闪退回安卓（纯主控模式防复发适配）](./解决UU远程开机闪退回安卓（纯主控模式防复发适配）/README.md)
   - 定位网易 UU 远程（`4.53.1`）在系统目录安装 `LimitLoadToSessionType=[LoginWindow, Aqua]` + `RunAtLoad` + `KeepAlive` 启动项（且即使 `controllable=false` 仍拉起 `UURemoteServer`），以及内嵌 `setuid root` 的 `UURemoteHelper.xpc` 每次启动 App 时无密码静默写回两个系统 plist 导致复发的根因。
   - 提供一键纯主控适配与防复发脚本 `uu_pure_controller.sh`（剥离 `UURemoteHelper` 的 `setuid` 位并保持官方代码签名完整、移除并禁用两个系统启动项、保留 Clash/TUN 不变、支持一键回滚），实测进桌面后裸开 `UURemote.app` 即可正常主控且零开机风险。

9. [解决隔空投送无法发现与Wi-Fi满速共存（PINPairing+AWDL驱动根因）](./解决隔空投送无法发现与Wi-Fi满速共存（PINPairing+AWDL驱动根因）/README.md)
   - 对照一加 Pad 2 Pro（`yzddmr6/onepluspad-2pro-macos`）与 OPPO Pad Mini（`GuangYiDing/OPPO-Pad-Mini-macOS-Release`）并结合 Y700 实机日志，定位原生 AirDrop 无法发现的 4 层叠加根因：`PINPairingAirDrop` 默认开启、旧版 `wifi-fix` 强杀 `awdl0`、`KeyStoreStandIn` 缺失 `selector 43/142/150/23`、以及 Wi-Fi AWDL `peerHeard` 门控与蓝牙 `0xfe29` 二次开关扫描转译缺失。
   - 提供现网一键修复与动态共存脚本 `fix_airdrop_coexist.sh`（实测已打通 Mac ↔ Y700 免配对码双向互传 + 动态 `wifi_ps=0` 提速与 `en0` 大流量自动抢占），并已将全套内核/驱动补丁（含 `PINPairingAirDrop=false`、`Sm8750Wifi` `peerHeard` 门控、`BaldurBtHciShim` `0xfd48..0xfd4e -> BT 5.0 ExtAdv` BLE 广播修复、`KeyStoreStandIn`）及宿主单测提交至上游 PR（[MiaM1ku/Y700-5th-Gen-macOS#10](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/10)）。

10. [跨设备无损剪贴板桥接（Mac-Y700原始格式与文件直传+AES加密）](./跨设备无损剪贴板桥接（Mac-Y700原始格式与文件直传+AES加密）/README.md)
    - 针对无 SEP 设备受 Apple IDS `VEN-PROD 6001` 阻断无法使用原生通用剪贴板（Universal Clipboard）的限制，提供零第三方依赖的纯原生 Swift（`AppKit` + `CryptoKit`）双向无损剪贴板桥接 `clip_bridge`（编译后 147 KB，RSS 5.5 MB，空闲单核 CPU ~0.10% / 0 网络发包）。
    - 支持全量 `NSPasteboardItem` 原始 UTI 字节级无损镜像与访达 `public.file-url` 原文件无损直传（解决粘贴只出 `aaa.jpeg` 文件名问题，实测 SHA-256 完全一致）；采用单条 AES-256-GCM 双向 TCP 长连接（Mac 客户端主动连平板服务端），规避 macOS 27 未签名 CLI 出站局域网 `errno=65` 拦截。

11. [解决GPU占用遥测缺失（AGXAccelerator补齐PerformanceStatistics字典）](./解决GPU占用遥测缺失（AGXAccelerator补齐PerformanceStatistics字典）/README.md)
    - 实机 SSH 确认 `AGXAccelerator` 底层硬件遥测 `BaldurGpuBusyPct` / `BaldurGpuFreqMhz` / `BaldurGpuTempDeciC` 均实时更新，但因驱动缺失标准 `PerformanceStatistics` 字典，导致官方活动监视器与 Status Trio 均无法显示 GPU 占用。
    - 提供 `BaldurAgxAccelerator.cpp` 内核补丁（在 `serializeProperties()` 与 `copyProperty()` 双路径动态发布 `Device/Renderer/Tiler Utilization %` 及 `GPU Activity(%)`），已提交上游 PR（[MiaM1ku/Y700-5th-Gen-macOS#18](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/18)）。
12. [解决AppleMusic无法在线播放（禁用HLS回退256kbpsAAC）](./解决AppleMusic无法在线播放（禁用HLS回退256kbpsAAC）/README.md)
    - 参考一加平板 2 Pro（`yzddmr6/onepluspad-2pro-macos#1053`），定位无 SEP 硬件下 `Music.app` 默认 HLS 串流因 `mobileactivationd` 禁用导致 `lskdd` 报 `-42765` 的根因。
    - 实机 SSH 验证写入 `com.apple.Music noHLS=true` 后自动回退渐进式 **256 kbps AAC（`.plus.aac.a.m4p`）** 并经 `FigCPEFP` / `fairplayd` 正常解码出声（`FIRST AUDIO FRAME`，进度连续推进，保留完整订阅校验；无损/杜比仍受限于 HLS）。已提交上游 PR（[MiaM1ku/Y700-5th-Gen-macOS#40](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/40)）。
13. [解决MacBook扩展屏幕到Y700黑屏（关闭AVConference-UDP与444协商）](./解决MacBook扩展屏幕到Y700黑屏（关闭AVConference-UDP与444协商）/README.md)
    - 双端实时日志定位：macOS 27.0.1 发送端默认走 `APEndpointStreamScreenUDP` 并强制编码 `HEVC_Main444_AutoLevel`（忽略平板 `receiverSupports444=false`），而 Y700 Iris VPU 仅允许 HEVC profile `1/2/3` 与 AVC 8-bit 4:2:0，报 `-12910` 致 `decodedFrameCount=0`；且平板端关闭 `AVConfBasedMirroringReceiverAllowAllDevices` 会使本机 `DisplaysExt` 隐藏设备（`-6723 kCanceledErr`）。
    - 提供双端一键脚本 `fix_airplay_mac_to_y700.sh`（平板保持 `hasUDPMirroringSupport` 并写 `receiverSupports444=false`，MacBook 切回经典 TCP `APEndpointStreamScreen` + 4:2:0 并重启）。实机验证 **`avc1` 硬解 `420f` `1662×1080`、`decoded 2036, dropped 0`、平均解码 `4 ms`、`black frames: 0`**。已提交上游 PR（[MiaM1ku/Y700-5th-Gen-macOS#41](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/41)）。
