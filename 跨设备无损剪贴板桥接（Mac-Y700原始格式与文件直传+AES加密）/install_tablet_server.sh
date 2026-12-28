#!/usr/bin/env bash
set -euo pipefail

# 在 Y700 五代（baldur / macOS）上编译并安装 clip_bridge 服务端（零第三方依赖）
# 使用单条双向加密 TCP 长连接，由 Mac 客户端主动连接平板，规避 macOS 27
# 对未签名 CLI 出站局域网连接的 EHOSTUNREACH (errno=65) 拦截。

PORT=24802
INTERVAL_MS=250

while [ $# -gt 0 ]; do
  case "$1" in
    --port) PORT="$2"; shift 2 ;;
    --interval) INTERVAL_MS="$2"; shift 2 ;;
    -h|--help)
      echo "用法: $0 [--port 24802] [--interval 250]"
      exit 0
      ;;
    *)
      echo "未知参数: $1" >&2
      exit 2
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/clip-bridge"
CFG_DIR="$HOME/.config/clip-bridge"
PSK_FILE="$CFG_DIR/psk"
PLIST_PATH="$HOME/Library/LaunchAgents/com.baldur.clip-bridge.server.plist"
LOG_FILE="/tmp/clip-bridge.log"

mkdir -p "$APP_DIR" "$CFG_DIR" "$HOME/Library/LaunchAgents"
chmod 700 "$CFG_DIR"

cp "$SCRIPT_DIR/clip_bridge.swift" "$APP_DIR/clip_bridge.swift"
swiftc -O -o "$APP_DIR/clip_bridge" "$APP_DIR/clip_bridge.swift"

if [ ! -f "$PSK_FILE" ]; then
  openssl rand -hex 32 > "$PSK_FILE"
  chmod 600 "$PSK_FILE"
  echo "==> 已生成新 PSK：$PSK_FILE（请复制到 Mac 端 ~/.config/clip-bridge/psk）"
else
  chmod 600 "$PSK_FILE"
  echo "==> 复用已有 PSK：$PSK_FILE"
fi

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.baldur.clip-bridge.server</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP_DIR}/clip_bridge</string>
    <string>--mode</string>
    <string>server</string>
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

launchctl bootout "gui/$(id -u)/com.baldur.clip-bridge.server" 2>/dev/null || true
pkill -x clip_bridge 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH"
echo "==> 已启动 com.baldur.clip-bridge.server（监听 0.0.0.0:${PORT}）"
echo "    日志: tail -f ${LOG_FILE}"
echo "    PSK : cat ${PSK_FILE}"
