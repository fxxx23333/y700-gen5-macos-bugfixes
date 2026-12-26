#!/bin/bash
set -euo pipefail

# 在 Y700 五代 macOS 27.3 (v0.2.9+) 上无损部署带「旁路供电」UI 的 baldur-osk 控制中心
# 支持：
#   sudo ./build_and_install_bypass_ui.sh                         # 使用预编译 prebuilt/baldur-osk 直接部署
#   sudo ./build_and_install_bypass_ui.sh --from-source /path/to/Y700-5th-Gen-macOS
#   sudo ./build_and_install_bypass_ui.sh --rollback              # 一键还原回原厂 org.baldur.osk

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PREBUILT_BIN="$SCRIPT_DIR/prebuilt/baldur-osk"
PATCH_FILE="$SCRIPT_DIR/patches/baldur-osk-bypass-charging-ui.patch"

TARGET_USER="${SUDO_USER:-$(stat -f '%Su' /dev/console)}"
TARGET_UID="$(id -u "$TARGET_USER")"
TARGET_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
[ -n "$TARGET_HOME" ] || TARGET_HOME="/Users/$TARGET_USER"

INSTALL_BIN="/usr/local/libexec/baldur-osk"
CUSTOM_LABEL="local.baldur.osk-custom"
CUSTOM_PLIST="$TARGET_HOME/Library/LaunchAgents/${CUSTOM_LABEL}.plist"
TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"

if [ "$(id -u)" -ne 0 ]; then
  echo "请使用 sudo 运行此脚本，例如：sudo $0"
  exit 1
fi

usage() {
  cat <<EOF
用法:
  sudo $0                                           使用本目录 prebuilt/baldur-osk 无损部署
  sudo $0 --from-source <Y700-5th-Gen-macOS 路径>   应用补丁、本地编译并部署
  sudo $0 --rollback                                还原为系统自带 /opt/baldur/libexec/baldur-osk
EOF
}

rollback() {
  echo "[1/3] 卸载自定义用户代理 $CUSTOM_LABEL..."
  launchctl bootout "gui/${TARGET_UID}/${CUSTOM_LABEL}" 2>/dev/null || true
  rm -f "$CUSTOM_PLIST" "$INSTALL_BIN"

  echo "[2/3] 重新启用系统原厂 org.baldur.osk..."
  launchctl enable "gui/${TARGET_UID}/org.baldur.osk" 2>/dev/null || true
  launchctl bootstrap "gui/${TARGET_UID}" /System/Library/LaunchAgents/org.baldur.osk.plist 2>/dev/null || true

  echo "[3/3] 校验运行状态..."
  sleep 1
  pgrep -fl baldur-osk || true
  echo "已还原回系统原厂 baldur-osk。"
}

MODE="prebuilt"
SRC_REPO=""

while [ $# -gt 0 ]; do
  case "$1" in
    --from-source)
      MODE="source"
      SRC_REPO="${2:-}"
      shift 2 || { usage; exit 1; }
      ;;
    --rollback)
      rollback
      exit 0
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "未知参数: $1"
      usage
      exit 1
      ;;
  esac
done

BIN_TO_INSTALL="$PREBUILT_BIN"
TMP_BUILD_DIR=""
cleanup() {
  if [ -n "$TMP_BUILD_DIR" ] && [ -d "$TMP_BUILD_DIR" ]; then
    rm -rf "$TMP_BUILD_DIR"
  fi
}
trap cleanup EXIT

if [ "$MODE" = "source" ]; then
  if [ -z "$SRC_REPO" ] || [ ! -f "$SRC_REPO/tools/baldur-osk/baldur-osk.m" ]; then
    echo "错误：未在 '$SRC_REPO/tools/baldur-osk/' 找到 baldur-osk.m"
    exit 1
  fi
  TMP_BUILD_DIR="$(mktemp -d /tmp/baldur-osk-build.XXXXXX)"
  cp -R "$SRC_REPO/tools/baldur-osk/." "$TMP_BUILD_DIR/"
  if ! grep -q "ccSelectBypassLimitPct" "$TMP_BUILD_DIR/BaldurControlCenter.h"; then
    echo "[编译] 正在应用旁路供电 UI 补丁..."
    patch -d "$TMP_BUILD_DIR" -p3 < "$PATCH_FILE"
  else
    echo "[编译] 源码已包含旁路供电 UI，跳过 patch。"
  fi
  echo "[编译] 正在编译 arm64 baldur-osk..."
  clang -arch arm64 -O2 -fobjc-arc -Wall -Wextra -Wno-unused-parameter \
    -framework Cocoa -framework Carbon -framework ApplicationServices \
    -framework IOKit -framework CoreGraphics -framework QuartzCore \
    -framework OpenDirectory -framework Security -framework LocalAuthentication \
    -o "$TMP_BUILD_DIR/baldur-osk" "$TMP_BUILD_DIR/baldur-osk.m"
  codesign --force --sign - "$TMP_BUILD_DIR/baldur-osk"
  BIN_TO_INSTALL="$TMP_BUILD_DIR/baldur-osk"
fi

if [ ! -f "$BIN_TO_INSTALL" ]; then
  echo "错误：找不到待安装的二进制文件 $BIN_TO_INSTALL"
  exit 1
fi

echo "[1/4] 安装到 $INSTALL_BIN（不触碰只读 /opt/baldur/libexec）..."
mkdir -p /usr/local/libexec
install -m 755 "$BIN_TO_INSTALL" "$INSTALL_BIN"
chown root:wheel "$INSTALL_BIN"
codesign --verify --verbose "$INSTALL_BIN"

echo "[2/4] 无弹窗写入 TCC 辅助功能授权..."
if [ -f "$TCC_DB" ]; then
  sqlite3 "$TCC_DB" "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags) VALUES ('kTCCServiceAccessibility', '$INSTALL_BIN', 1, 2, 4, 1, 0);"
fi

echo "[3/4] 写入桌面用户 LaunchAgent ($CUSTOM_PLIST)..."
mkdir -p "$TARGET_HOME/Library/LaunchAgents"
cat > "$CUSTOM_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${CUSTOM_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${INSTALL_BIN}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>ProcessType</key>
  <string>Interactive</string>
</dict>
</plist>
PLIST
chown "${TARGET_USER}:staff" "$CUSTOM_PLIST"
chmod 644 "$CUSTOM_PLIST"

echo "[4/4] 切换桌面会话至新版 baldur-osk（保留 LoginWindow 原厂虚拟键盘）..."
launchctl disable "gui/${TARGET_UID}/org.baldur.osk" 2>/dev/null || true
launchctl bootout "gui/${TARGET_UID}/org.baldur.osk" 2>/dev/null || true
launchctl bootout "gui/${TARGET_UID}/${CUSTOM_LABEL}" 2>/dev/null || true
launchctl bootstrap "gui/${TARGET_UID}" "$CUSTOM_PLIST"
sleep 1

echo "=== 部署校验 ==="
pgrep -fl baldur-osk || true
ioreg -r -c BaldurPower 2>/dev/null | grep -E "ChargeLimitPercent|ChargeLimitHeld|FirmwareChargeLimitUA" || true
echo "完成！点击菜单栏右上角控制中心图标即可使用「旁路供电」卡片。"
