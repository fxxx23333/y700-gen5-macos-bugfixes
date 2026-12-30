#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# 解决 MacBook 通过「系统设置 -> 显示器」将 Y700 五代（macOS）作为扩展/镜像外接显示器时黑屏的问题。
#
# 根因（双端实时日志已验证）：
#   1) MacBook (macOS 27.0.1) 默认走 AVConference UDP 镜像（APEndpointStreamScreenUDP），
#      即使平板写入 receiverSupports444=false，发送端仍强制编码 HEVC_Main444_AutoLevel（2300x368 tile）。
#   2) Y700 的 Sm8750VideoVTHost / Iris VPU 仅允许 HEVC profile 1/2/3 与 AVC 8-bit 4:2:0，
#      解码器初始化报 -12910 (kVTVideoDecoderUnsupportedDataFormatErr)，decodedFrameCount=0（全黑）。
#   3) 不能在平板端关闭 AVConfBasedMirroringReceiverAllowAllDevices，否则 /info 缺少
#      hasUDPMirroringSupport，macOS 27.0.1 DisplaysExt 会报 -6723 kCanceledErr 并隐藏平板。
#
# 用法：
#   sudo ./fix_airplay_mac_to_y700.sh receiver       # 在 Y700 平板执行
#   sudo ./fix_airplay_mac_to_y700.sh sender         # 在 MacBook 执行（SIP 开启时需重启生效）
#   ./fix_airplay_mac_to_y700.sh status [平板IP]     # 查看配置及 /info 状态
#   sudo ./fix_airplay_mac_to_y700.sh uninstall      # 回滚删除本脚本写入的配置
set -u

PLIST=/Library/Preferences/com.apple.airplay

usage() {
    cat <<'EOF'
Usage:
  sudo fix_airplay_mac_to_y700.sh receiver       # Y700 接收端：写入 receiverSupports444=false（保留 UDP 可见）
  sudo fix_airplay_mac_to_y700.sh sender         # MacBook 发送端：强制切回经典 TCP APEndpointStreamScreen + 4:2:0
  fix_airplay_mac_to_y700.sh status [target_ip]  # 查看本地 AirPlay 配置与可选接收端 /info 摘要
  sudo fix_airplay_mac_to_y700.sh uninstall      # 回滚并删除本脚本写入的所有键
EOF
}

need_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "错误：请使用 sudo 运行" >&2
        exit 1
    fi
}

cmd="${1:-status}"
case "$cmd" in
    receiver)
        need_root
        /usr/bin/defaults delete "$PLIST" AVConfBasedMirroringReceiverAllowAllDevices 2>/dev/null || true
        /usr/bin/defaults write "$PLIST" receiverSupports444 -bool false
        /usr/bin/killall cfprefsd 2>/dev/null || true
        # 平板上实际监听 TCP :7000 的进程是 ControlCenter
        if [ -n "${SUDO_USER:-}" ]; then
            /usr/bin/su - "$SUDO_USER" -c 'killall ControlCenter 2>/dev/null || true'
        else
            /usr/bin/killall ControlCenter 2>/dev/null || true
        fi
        echo "已应用 Y700 接收端配置："
        /usr/bin/defaults read "$PLIST"
        echo "提示：已重启 ControlCenter 以重新加载 AirPlay 接收端 (:7000)。"
        ;;
    sender)
        need_root
        /usr/bin/defaults write "$PLIST" AVConfBasedMirroringSenderAllowAllDevices -bool false
        /usr/bin/defaults write "$PLIST" AVConferenceBasedScreenMirroring -int 0
        /usr/bin/defaults write "$PLIST" senderSupports4k60444 -int 0
        /usr/bin/killall cfprefsd 2>/dev/null || true
        echo "已应用 MacBook 发送端配置："
        /usr/bin/defaults read "$PLIST"
        if /bin/launchctl kickstart -k system/com.apple.AirPlayXPCHelper 2>/dev/null; then
            echo "已重启 AirPlayXPCHelper。"
        else
            echo "提示：SIP 拦截了 AirPlayXPCHelper 热重启（错误 150），请重启一次 MacBook 使配置生效。"
        fi
        ;;
    status)
        echo "=== $PLIST ==="
        /usr/bin/defaults read "$PLIST" 2>&1 || true
        if [ -n "${2:-}" ]; then
            echo "=== http://${2}:7000/info ==="
            /usr/bin/curl --noproxy '*' -sS -m 5 -H "User-Agent: AirPlay/980.77.5" "http://${2}:7000/info" | \
                /usr/bin/python3 -c "import sys,plistlib; b=sys.stdin.buffer.read(); d=plistlib.loads(b) if b else {}; print({k:d.get(k) for k in ('name','model','osBuildVersion','hasUDPMirroringSupport','receiverHDRCapability','features')})"
        fi
        ;;
    uninstall)
        need_root
        for k in receiverSupports444 AVConfBasedMirroringReceiverAllowAllDevices \
                 AVConfBasedMirroringSenderAllowAllDevices AVConferenceBasedScreenMirroring senderSupports4k60444; do
            /usr/bin/defaults delete "$PLIST" "$k" 2>/dev/null || true
        done
        /usr/bin/killall cfprefsd 2>/dev/null || true
        echo "已移除 $PLIST 中本脚本写入的配置键。"
        echo "提示：MacBook 需重启（Y700 可重启 ControlCenter 或重启）以恢复默认行为。"
        ;;
    -h|--help|help)
        usage
        ;;
    *)
        usage >&2
        exit 1
        ;;
esac
