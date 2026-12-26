# y700五代刷macOS解决bug

联想拯救者 Y700 五代（`TB323FU` / `baldur`，高通 SM8850）原生运行 macOS 27.3（基于 `MiaM1ku/Y700-5th-Gen-macOS`）过程中的实机问题排查、根因记录、UEFI 图形双系统启动菜单与一键修复脚本集合。

## 收录目录

1. [解决Wi-Fi速度低（由网卡100%占用导致）](./解决Wi-Fi速度低（由网卡100%占用导致）/README.md)
   - 修复 `awdl0` 卡死在 100% 占空比抢占 WCN7860 射频导致上网极慢 / 超时的问题，并持久化关闭 Wi-Fi 省电（实测下载速度：`0 B/s` → **7.83 – 9.37 MB/s**）。
   - 提供两套并行方案（二选一，互切自动停用另一套）：**方案一 [`fix_wifi_awdl.sh`](./解决Wi-Fi速度低（由网卡100%占用导致）/fix_wifi_awdl.sh)**（彻底关停 `awdl0` 极致稳妥满速）；**方案二 [`fix_wifi_awdl_smart.sh`](./解决Wi-Fi速度低（由网卡100%占用导致）/fix_wifi_awdl_smart.sh)**（参考 [`juniorWee/y700-gen5-macos`](https://github.com/juniorWee/y700-gen5-macos) 驱动补丁思路，`en0` 流量最高优先、保留原生 AirDrop 并在传输结束 6 秒后自动回退）。

2. [解决USB-OTG无响应（UEFI冷启动USB30电源域未开启）](./解决USB-OTG无响应（UEFI冷启动USB30电源域未开启）/README.md)
   - 解决脱离电脑线刷、从安卓直接重启进 macOS 时 `GCC_USB30_PRIM_GDSC` 处于折叠关闭状态（`0x0222f801`），导致 `Sm8750UsbHost` 报 `the core is not powered/clocked` 且外接键鼠/扩展坞无响应的问题。
   - 实测状态：`GDSC=0222f801 (stuck / boot-failed)` → **`GDSC=fa22f800 (running / live)`，USB 2.1 Hub 与键鼠即插即用（480 Mbps，`PORTSC=0e000e03`）**。

3. [双系统图形启动菜单（Android-macOS开机选择GUI）](./双系统图形启动菜单（Android-macOS开机选择GUI）/README.md)
   - 原生 AArch64 UEFI 图形化开机引导菜单 `BaldurBootGui.efi`（横屏 3040×1904，支持实体音量键选择、电源键确认、8 秒倒计时默认进安卓、组合键 180° 翻转、内置 SM8850 USB30 冷启动修复）+ KernelSU 自动预置模块 `dualboot_bootmenu`，实现**每次重启都能图形化切换 Android / macOS**，且严格保留 `tries=1` 硬件防砖回退机制。
