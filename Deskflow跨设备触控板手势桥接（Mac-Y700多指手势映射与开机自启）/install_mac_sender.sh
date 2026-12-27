#!/bin/bash
set -euo pipefail

# 在主机 Mac 上一键编译安装 Deskflow+.app 并配置开机自启 / 崩溃守护（LaunchAgent）
# 用法：
#   ./install_mac_sender.sh                     # 使用默认目标平板 IP (192.168.0.102)
#   ./install_mac_sender.sh --target 192.168.x.x

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_SWIFT="$SCRIPT_DIR/src/DeskflowPlus.swift"
TARGET_IP=""

while [ $# -gt 0 ]; do
  case "$1" in
    --target)
      TARGET_IP="${2:-}"
      shift 2 || exit 1
      ;;
    *)
      echo "未知参数: $1"
      exit 1
      ;;
  esac
done

APP_DIR="/Applications/Deskflow+.app"
BIN_PATH="$APP_DIR/Contents/MacOS/DeskflowPlus"
PLIST_PATH="$HOME/Library/LaunchAgents/com.local.deskflow-plus.plist"

TMP_SRC="$(mktemp /tmp/DeskflowPlus.XXXXXX.swift)"
trap 'rm -f "$TMP_SRC"' EXIT
cp "$SRC_SWIFT" "$TMP_SRC"

if [ -n "$TARGET_IP" ]; then
  sed -i '' "s/var targetHost = \".*\"/var targetHost = \"${TARGET_IP}\"/" "$TMP_SRC"
fi

echo "[1/3] 编译 /Applications/Deskflow+.app..."
mkdir -p "$APP_DIR/Contents/MacOS"
cat > "$APP_DIR/Contents/Info.plist" <<'INFO'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>DeskflowPlus</string>
  <key>CFBundleIdentifier</key>
  <string>com.local.deskflow-plus</string>
  <key>CFBundleName</key>
  <string>Deskflow+</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleVersion</key>
  <string>1.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
INFO

swiftc -O \
  -F /System/Library/PrivateFrameworks \
  -framework AppKit -framework CoreGraphics -framework Foundation -framework MultitouchSupport \
  "$TMP_SRC" -o "$BIN_PATH"
codesign --force --sign - "$APP_DIR"

echo "[2/3] 写入开机自启与保活 LaunchAgent ($PLIST_PATH)..."
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.local.deskflow-plus</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN_PATH}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>StandardOutPath</key>
  <string>/tmp/deskflow-plus.log</string>
  <key>StandardErrorPath</key>
  <string>/tmp/deskflow-plus.log</string>
</dict>
</plist>
PLIST
chmod 644 "$PLIST_PATH"

echo "[3/3] 启动并校验 com.local.deskflow-plus..."
pkill -x DeskflowPlus 2>/dev/null || true
sleep 0.5
launchctl bootout "gui/$(id -u)/com.local.deskflow-plus" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH"
sleep 1
pgrep -fl DeskflowPlus
launchctl print "gui/$(id -u)/com.local.deskflow-plus" | grep -E "state =|pid =" | head -n 4
echo "Mac 端 Deskflow+ 已配置开机自启并运行中！"
