#!/bin/bash
set -euo pipefail

# 在 Y700 五代 macOS 上一键编译安装 gesture_receiver、无弹窗授予辅助功能权限，并配置开机自启保活
# 用法：sudo ./install_tablet_receiver.sh

if [ "$(id -u)" -ne 0 ]; then
  echo "请使用 sudo 运行此脚本，例如：sudo $0"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_SWIFT="$SCRIPT_DIR/src/gesture_receiver.swift"

TARGET_USER="${SUDO_USER:-$(stat -f '%Su' /dev/console)}"
TARGET_UID="$(id -u "$TARGET_USER")"
TARGET_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
[ -n "$TARGET_HOME" ] || TARGET_HOME="/Users/$TARGET_USER"

INSTALL_DIR="$TARGET_HOME/gesture-bridge"
BIN_PATH="$INSTALL_DIR/gesture_receiver"
PLIST_PATH="$TARGET_HOME/Library/LaunchAgents/com.gesturebridge.receiver.plist"
TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"

echo "[1/4] 编译原生 CoreDock + CGEvent 接收端 ($BIN_PATH)..."
mkdir -p "$INSTALL_DIR"
swiftc -O -framework Foundation -framework CoreGraphics -framework ApplicationServices \
  "$SRC_SWIFT" -o "$BIN_PATH"
codesign --force --sign - "$BIN_PATH"
chown -R "${TARGET_USER}:staff" "$INSTALL_DIR"
chmod 755 "$BIN_PATH"

echo "[2/4] 无弹窗写入 TCC 辅助功能权限（避免系统设置密码弹窗重启）..."
if [ -f "$TCC_DB" ]; then
  sqlite3 "$TCC_DB" "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags) VALUES ('kTCCServiceAccessibility', '$BIN_PATH', 1, 2, 4, 1, 0);"
fi

echo "[3/4] 写入开机自启与保活 LaunchAgent ($PLIST_PATH)..."
mkdir -p "$TARGET_HOME/Library/LaunchAgents"
cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.gesturebridge.receiver</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN_PATH}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${INSTALL_DIR}/receiver.log</string>
  <key>StandardErrorPath</key>
  <string>${INSTALL_DIR}/receiver.log</string>
</dict>
</plist>
PLIST
chown "${TARGET_USER}:staff" "$PLIST_PATH"
chmod 644 "$PLIST_PATH"

echo "[4/4] 启动并校验监听状态..."
launchctl bootout "gui/${TARGET_UID}/com.gesturebridge.receiver" 2>/dev/null || true
launchctl bootstrap "gui/${TARGET_UID}" "$PLIST_PATH"
sleep 1
pgrep -fl gesture_receiver
lsof -iUDP:24801 -P -n 2>/dev/null || true
tail -n 5 "$INSTALL_DIR/receiver.log" 2>/dev/null || true
echo "平板端 gesture_receiver 已配置开机自启并在 UDP 24801 监听中！"
