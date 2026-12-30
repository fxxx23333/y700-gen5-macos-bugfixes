#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# 禁用 Apple Music 默认 HLS 串流（noHLS=true），回退至渐进式 256 kbps AAC (.m4p) + FigCPEFP/fairplayd 解密。
# 用法：
#   sh fix_apple_music_nohls.sh [install|status|uninstall]
# 需写入系统级 /Library/Preferences/com.apple.Music 时请加 sudo；不加 sudo 则仅作用于当前用户域。
set -eu

DOMAIN="com.apple.Music"
SYS_DOMAIN="/Library/Preferences/com.apple.Music"
ACTION="${1:-install}"

read_pref() {
    /usr/bin/defaults read "$1" noHLS 2>/dev/null || echo "(unset)"
}

case "$ACTION" in
install)
    if [ "$(id -u)" -eq 0 ]; then
        /usr/bin/defaults write "$SYS_DOMAIN" noHLS -bool true
        printf '已写入系统级: %s noHLS = %s\n' "$SYS_DOMAIN" "$(read_pref "$SYS_DOMAIN")"
        if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
            /usr/bin/sudo -u "$SUDO_USER" /usr/bin/defaults write "$DOMAIN" noHLS -bool true
            printf '已写入用户域 (%s): %s noHLS = %s\n' "$SUDO_USER" "$DOMAIN" "$(/usr/bin/sudo -u "$SUDO_USER" /usr/bin/defaults read "$DOMAIN" noHLS 2>/dev/null || echo "(unset)")"
        fi
    else
        /usr/bin/defaults write "$DOMAIN" noHLS -bool true
        printf '已写入用户域: %s noHLS = %s\n' "$DOMAIN" "$(read_pref "$DOMAIN")"
    fi
    /usr/bin/killall Music 2>/dev/null || true
    printf '完成。请重新打开「音乐」（Music.app）并播放常规 256 kbps AAC 在线曲目。\n'
    printf '注意：无损（ALAC）与杜比全景声仅通过 HLS 提供，仍不可用。\n'
    ;;
status)
    printf '系统级 (%s): noHLS = %s\n' "$SYS_DOMAIN" "$(read_pref "$SYS_DOMAIN")"
    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        printf '用户域 (%s): noHLS = %s\n' "$SUDO_USER" "$(/usr/bin/sudo -u "$SUDO_USER" /usr/bin/defaults read "$DOMAIN" noHLS 2>/dev/null || echo "(unset)")"
    else
        printf '用户域 (%s): noHLS = %s\n' "${USER:-current}" "$(read_pref "$DOMAIN")"
    fi
    ;;
uninstall)
    if [ "$(id -u)" -eq 0 ]; then
        /usr/bin/defaults delete "$SYS_DOMAIN" noHLS 2>/dev/null || true
        printf '已清理系统级: %s noHLS = %s\n' "$SYS_DOMAIN" "$(read_pref "$SYS_DOMAIN")"
        if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
            /usr/bin/sudo -u "$SUDO_USER" /usr/bin/defaults delete "$DOMAIN" noHLS 2>/dev/null || true
            printf '已清理用户域 (%s)\n' "$SUDO_USER"
        fi
    else
        /usr/bin/defaults delete "$DOMAIN" noHLS 2>/dev/null || true
        printf '已清理用户域: %s noHLS = %s\n' "$DOMAIN" "$(read_pref "$DOMAIN")"
    fi
    /usr/bin/killall Music 2>/dev/null || true
    printf '已回滚并结束 Music 进程。\n'
    ;;
*)
    printf '用法: %s [install|status|uninstall]\n' "$0" >&2
    exit 1
    ;;
esac
