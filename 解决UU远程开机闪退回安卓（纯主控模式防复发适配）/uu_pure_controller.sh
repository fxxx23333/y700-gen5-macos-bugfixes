#!/usr/bin/env bash
set -euo pipefail

# Y700 Gen 5 macOS — 网易 UU 远程「纯主控模式」一键适配与防复发脚本
# 用途：
#   1. 剥离 UURemoteHelper.xpc 的 setuid root 权限（阻止打开 App 时静默写回系统启动项，且不破坏官方代码签名）
#   2. 停用并移除 com.netease.uuremote.agent（LoginWindow+Aqua）与 com.netease.uuremote.daemon 两个系统启动项（自动备份）
#   3. 关闭 /Users/Shared/UURemote/Shared/pub/setting.config 中的 auto_launch 与 controllable
#   4. 绝不触碰 Clash/TUN 或其他无关系统启动项
#
# 用法：
#   sudo ./uu_pure_controller.sh apply    # 应用纯主控模式 + 防复发（UU 每次升级后需重新执行一次）
#   ./uu_pure_controller.sh status        # 查看当前状态与防复发是否生效
#   sudo ./uu_pure_controller.sh restore  # 一键回滚恢复原版后台服务

APP_PATH="/Applications/UURemote.app"
HELPER_BIN="$APP_PATH/Contents/XPCServices/UURemoteHelper.xpc/Contents/MacOS/UURemoteHelper"
AGENT_PLIST="/Library/LaunchAgents/com.netease.uuremote.agent.plist"
DAEMON_PLIST="/Library/LaunchDaemons/com.netease.uuremote.daemon.plist"
AGENT_LABEL="com.netease.uuremote.agent"
DAEMON_LABEL="com.netease.uuremote.daemon"
SETTING_CONFIG="/Users/Shared/UURemote/Shared/pub/setting.config"

resolve_target_user() {
    local u=""
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        u="$SUDO_USER"
    else
        u="$(stat -f "%Su" /dev/console 2>/dev/null || true)"
    fi
    if [ -z "$u" ] || [ "$u" = "root" ] || [ "$u" = "loginwindow" ]; then
        u="$(id -un)"
    fi
    echo "$u"
}

TARGET_USER="$(resolve_target_user)"
TARGET_UID="$(id -u "$TARGET_USER")"
TARGET_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
[ -n "$TARGET_HOME" ] || TARGET_HOME="/Users/$TARGET_USER"
BACKUP_DIR="$TARGET_HOME/Backups/uuremote-orig"

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "错误：此操作需要 root 权限，请使用 sudo 运行。" >&2
        exit 1
    fi
}

cmd_status() {
    echo "=== UU 远程纯主控模式状态巡检 ==="
    echo "目标用户: $TARGET_USER (UID: $TARGET_UID)"
    echo ""

    echo "[1] UURemoteHelper 权限（无 's' 即已阻止静默提权写回）:"
    if [ -f "$HELPER_BIN" ]; then
        ls -la "$HELPER_BIN"
        if [ -u "$HELPER_BIN" ]; then
            echo "  ⚠ 警告：仍带有 setuid root 位，打开 UU 远程时会悄悄写回系统启动项！"
        else
            echo "  ✓ 已剥离 setuid 位（安全）"
        fi
    else
        echo "  (未找到 $HELPER_BIN，可能尚未安装 UURemote.app)"
    fi
    echo ""

    echo "[2] 系统级启动项文件:"
    for p in "$AGENT_PLIST" "$DAEMON_PLIST"; do
        if [ -e "$p" ]; then
            echo "  ⚠ 存在: $p"
        else
            echo "  ✓ 不存在: $p"
        fi
    done
    echo ""

    echo "[3] launchctl 禁用状态:"
    launchctl print-disabled system 2>/dev/null | grep -i uuremote || echo "  (system 域无记录)"
    launchctl print-disabled "gui/$TARGET_UID" 2>/dev/null | grep -i uuremote || echo "  (gui/$TARGET_UID 域无记录)"
    echo ""

    echo "[4] setting.config 配置:"
    if [ -f "$SETTING_CONFIG" ]; then
        cat "$SETTING_CONFIG"
        echo ""
    else
        echo "  (未找到 $SETTING_CONFIG)"
    fi
    echo ""

    echo "[5] 当前运行中的 UU 进程:"
    pgrep -fl "UURemote" || echo "  (无运行中的 UU 进程)"
}

cmd_apply() {
    require_root

    if [ ! -d "$APP_PATH" ]; then
        echo "错误：未找到 $APP_PATH，请先安装网易 UU 远程后再运行本脚本。" >&2
        exit 1
    fi

    echo "[1/5] 备份原始系统启动项到 $BACKUP_DIR ..."
    mkdir -p "$BACKUP_DIR"
    [ -f "$AGENT_PLIST" ] && cp -f "$AGENT_PLIST" "$BACKUP_DIR/"
    [ -f "$DAEMON_PLIST" ] && cp -f "$DAEMON_PLIST" "$BACKUP_DIR/"
    chown -R "$TARGET_USER:staff" "$BACKUP_DIR" 2>/dev/null || true

    echo "[2/5] 剥离 UURemoteHelper 的 setuid root 位（防止打开 App 时悄悄写回 plist）..."
    if [ -f "$HELPER_BIN" ]; then
        chmod u-s "$HELPER_BIN"
    fi

    echo "[3/5] 停用、永久禁用并移除两个 UU 系统启动项（不影响其他启动项 / Clash / TUN）..."
    launchctl bootout "gui/$TARGET_UID/$AGENT_LABEL" 2>/dev/null || true
    launchctl bootout "system/$DAEMON_LABEL" 2>/dev/null || true
    launchctl disable "gui/$TARGET_UID/$AGENT_LABEL" 2>/dev/null || true
    launchctl disable "system/$DAEMON_LABEL" 2>/dev/null || true
    rm -f "$AGENT_PLIST" "$DAEMON_PLIST"

    # 仅终止后台代理/守护/被控推流进程，保留或按需重启主程序由用户决定
    pkill -f "/Applications/UURemote.app/Contents/MacOS/UURemoteService" 2>/dev/null || true
    pkill -f "/Applications/UURemote.app/Contents/MacOS/UURemoteDaemon" 2>/dev/null || true
    pkill -f "/Applications/UURemote.app/Contents/Helpers/UURemoteServer" 2>/dev/null || true

    echo "[4/5] 关闭 setting.config 中的 auto_launch 与 controllable ..."
    if [ -f "$SETTING_CONFIG" ] && command -v python3 >/dev/null 2>&1; then
        python3 - "$SETTING_CONFIG" <<'PYEOF'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
try:
    d = json.loads(p.read_text(encoding="utf-8"))
except Exception:
    sys.exit(0)
d["auto_launch"] = False
d["controllable"] = False
p.write_text(json.dumps(d, ensure_ascii=False), encoding="utf-8")
PYEOF
    fi

    echo "[5/5] 校验 UURemote.app 代码签名完整性..."
    if codesign --verify --deep --strict "$APP_PATH" 2>/dev/null; then
        echo "  ✓ 代码签名完整有效"
    else
        echo "  ⚠ 代码签名校验未通过（请检查 App 是否完整）"
    fi

    echo ""
    echo "完成！现在可以直接打开 /Applications/UURemote.app 作为纯主控使用。"
    echo "注意：若后续在 UU 内执行了版本升级或重装 .pkg，请重新运行一次 sudo $0 apply。"
    echo ""
    cmd_status
}

cmd_restore() {
    require_root

    echo "[1/3] 恢复 UURemoteHelper 的 setuid root 位..."
    if [ -f "$HELPER_BIN" ]; then
        chmod u+s "$HELPER_BIN"
    fi

    echo "[2/3] 恢复两个系统级 plist..."
    local src_agent="$BACKUP_DIR/com.netease.uuremote.agent.plist"
    local src_daemon="$BACKUP_DIR/com.netease.uuremote.daemon.plist"
    [ -f "$src_agent" ] || src_agent="$APP_PATH/Contents/Resources/com.netease.uuremote.agent.plist"
    [ -f "$src_daemon" ] || src_daemon="$APP_PATH/Contents/Resources/com.netease.uuremote.daemon.plist"

    if [ -f "$src_agent" ]; then
        cp -f "$src_agent" "$AGENT_PLIST"
        chown root:wheel "$AGENT_PLIST"
        chmod 0644 "$AGENT_PLIST"
    fi
    if [ -f "$src_daemon" ]; then
        cp -f "$src_daemon" "$DAEMON_PLIST"
        chown root:wheel "$DAEMON_PLIST"
        chmod 0644 "$DAEMON_PLIST"
    fi

    echo "[3/3] 重新启用并拉起原版服务..."
    launchctl enable "system/$DAEMON_LABEL" 2>/dev/null || true
    launchctl enable "gui/$TARGET_UID/$AGENT_LABEL" 2>/dev/null || true
    [ -f "$DAEMON_PLIST" ] && launchctl bootstrap system "$DAEMON_PLIST" 2>/dev/null || true
    [ -f "$AGENT_PLIST" ] && launchctl bootstrap "gui/$TARGET_UID" "$AGENT_PLIST" 2>/dev/null || true

    echo "已恢复原版 UU 远程后台服务。"
    cmd_status
}

case "${1:-}" in
    apply)
        cmd_apply
        ;;
    status)
        cmd_status
        ;;
    restore)
        cmd_restore
        ;;
    *)
        echo "用法: $0 {apply|status|restore}"
        echo "  sudo $0 apply    - 切换为纯主控模式并启用防复发保护"
        echo "  $0 status        - 检查当前状态"
        echo "  sudo $0 restore  - 一键回滚恢复原版后台服务"
        exit 1
        ;;
esac
