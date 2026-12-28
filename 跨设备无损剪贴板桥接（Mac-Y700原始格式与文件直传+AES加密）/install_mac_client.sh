#!/usr/bin/env bash
set -euo pipefail

# 在主机 Mac 上编译并安装 clip_bridge 客户端（零第三方依赖）

PEER_IP=""
PORT=24802
INTERVAL_MS=250

while [ $# -gt 0 ]; do
  case "$1" in
    --peer) PEER_IP="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --interval) INTERVAL_MS="$2"; shift 2 ;;
    -h|--help)
      echo "用法: $0 --peer <Y700局域网IP> [--port 24802] [--interval 250]"
      exit 0
      ;;
    *)
      echo "未知参数: $1" >&2
      exit 2
      ;;
  esac
done

if [ -z "$PEER_IP" ]; then
  echo "错误：必须指定 --peer <Y700局域网IP>" >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/clip-bridge"
CFG_DIR="$HOME/.config/clip-bridge"
PSK_FILE="$CFG_DIR/psk"
PLIST_PATH="$HOME/Library/LaunchAgents/com.baldur.clip-bridge.client.plist"
LOG_FILE="/tmp/clip-bridge.log"

mkdir -p "$APP_DIR" "$CFG_DIR" "$HOME/Library/LaunchAgents"
chmod 700 "$CFG_DIR"

if [ ! -f "$PSK_FILE" ]; then
  echo "错误：未找到 $PSK_FILE，请先从平板复制同名 PSK 文件（chmod 600）" >&2
  exit 2
fi
chmod 600 "$PSK_FILE"

cp "$SCRIPT_DIR/clip_bridge.swift" "$APP_DIR/clip_bridge.swift"
swiftc -O -o "$APP_DIR/clip_bridge" "$APP_DIR/clip_bridge.swift"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.baldur.clip-bridge.client</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP_DIR}/clip_bridge</string>
    <string>--mode</string>
    <string>client</string>
    <string>--peer</string>
    <string>${PEER_IP}</string>
    <string>--port</string>
    <string>${PORT}</string>
    <string>--interval</string>
    <string>${INTERVAL_MS}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>StandardOutPath</key>
  <string>${LOG_FILE}</string>
  <key>StandardErrorPath</key>
  <string>${LOG_FILE}</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/com.baldur.clip-bridge.client" 2>/dev/null || true
pkill -x clip_bridge 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH"
echo "==> 已启动 com.baldur.clip-bridge.client（连接 ${PEER_IP}:${PORT}）"
echo "    日志: tail -f ${LOG_FILE}"
