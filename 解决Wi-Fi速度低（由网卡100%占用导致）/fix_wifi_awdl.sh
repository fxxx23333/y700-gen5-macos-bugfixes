#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Y700 五代（TB323FU / baldur）macOS 27.3 隔空投送（AirDrop）修复与 Wi-Fi 动态共存脚本
#
# 解决两大叠加根因：
#   1. 协议层（参考一加 Pad 2 Pro yzddmr6/onepluspad-2pro-macos a039a536）：
#      macOS 27 默认开启 AirDrop 6 位配对码（PINPairingAirDrop），同 Apple 账户设备
#      会丢弃 _airdrop._tcp 并仅查询 Apple 服务器设备列表（无 SEP 被拒 6001）。
#      关闭 PINPairingAirDrop 后，两边设为「所有人」即可免码双向发现与互传。
#   2. 射频共存层（参考 juniorWee/y700-gen5-macos Station-First 思想 + Y700 v1.1 功耗实测）：
#      在未合入内核级 peerHeard 门控补丁前，默认保持 wifi_ps=1 + awdl0 DOWN 以维持
#      en0 满速与低待机功耗；当系统/BLE/访达/分享面板唤醒 AirDrop 时自动放行发现窗口，
#      检测到真实单播传输会话后全程保持畅通，传输结束 8 秒后自动回落恢复 en0 满速。
# ==============================================================================

LABEL="local.baldur.airdrop-coexist"
CONFLICT_LABELS=("local.baldur.wifi-fix" "local.baldur.wifi-awdl-smart")
CONFLICT_FILES=(
  "/Library/LaunchDaemons/local.baldur.wifi-fix.plist"
  "/usr/local/sbin/baldur-wifi-fix.sh"
  "/Library/LaunchDaemons/local.baldur.wifi-awdl-smart.plist"
  "/usr/local/sbin/baldur-wifi-awdl-smart.sh"
)

DAEMON_SCRIPT="/usr/local/sbin/baldur-airdrop-coexist.sh"
PLIST_PATH="/Library/LaunchDaemons/${LABEL}.plist"
STATE_FILE="/var/run/baldur-airdrop-coexist.state"
LOG_FILE="/var/log/baldur-airdrop-coexist.log"
BOOST_FILE="/tmp/baldur_airdrop_boost"
SHARING_PREF="/Library/Preferences/com.apple.Sharing"

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "请使用 sudo 运行本脚本，例如：sudo $0 ${1:-install}" >&2
    exit 1
  fi
}

get_console_user() {
  stat -f '%Su' /dev/console 2>/dev/null || echo ""
}

apply_airdrop_prefs() {
  echo "==> 配置 macOS 27 AirDrop 免 6 位配对码（PINPairingAirDrop=false）..."
  defaults write "$SHARING_PREF" PINPairingAirDrop -bool false
  chmod 644 "${SHARING_PREF}.plist" 2>/dev/null || true

  local cuser
  cuser="$(get_console_user)"
  if [ -n "$cuser" ] && [ "$cuser" != "root" ] && [ "$cuser" != "loginwindow" ]; then
    sudo -u "$cuser" defaults write com.apple.Sharing PINPairingAirDrop -bool false 2>/dev/null || true
    sudo -u "$cuser" defaults write com.apple.sharingd DiscoverableMode -string Everyone 2>/dev/null || true
  fi

  killall sharingd rapportd 2>/dev/null || true
}

cmd_install() {
  require_root install
  local target_ps=1
  if [ "${1:-}" = "--ps0" ]; then
    target_ps=0
  fi

  echo "==> [0/4] 清理旧版冲突守护进程（wifi-fix / wifi-awdl-smart）..."
  for cl in "${CONFLICT_LABELS[@]}"; do
    launchctl bootout "system/${cl}" 2>/dev/null || true
  done
  for cf in "${CONFLICT_FILES[@]}"; do
    rm -f "$cf"
  done

  echo "==> [1/4] 写入 AirDrop 与 Wi-Fi 动态共存守护脚本: $DAEMON_SCRIPT (target_ps=${target_ps})"
  mkdir -p /usr/local/sbin
  cat > "$DAEMON_SCRIPT" <<EOS
#!/bin/sh
# AirDrop (awdl0) & Wi-Fi (en0-first, wifi_ps=${target_ps}) coexistence daemon
# for Lenovo Legion Tab Y700 5th Gen (TB323FU / baldur) running macOS 27.3.

STATE_FILE="/var/run/baldur-airdrop-coexist.state"
LOG_FILE="/var/log/baldur-airdrop-coexist.log"
BOOST_FILE="/tmp/baldur_airdrop_boost"
ALLOW_FILE="/tmp/allow_awdl"
TARGET_WIFI_PS=${target_ps}

POLL_IDLE_SEC=2
POLL_ACTIVE_SEC=1
SESSION_HOLD_SEC=8          # Keep awdl0 UP for 8s after last AirDrop data activity
DISCOVERY_IDLE_SEC=35       # Discovery window for Finder/BLE/AWDL wakeups when en0 is idle
DISCOVERY_ACTIVE_SEC=12     # Shorter window when en0 has interactive traffic
UI_CLOSE_GRACE_SEC=5        # Fast fallback to STA_PRIORITY once Share Sheet/AirDropUI closes
UI_CHECK_INTERVAL_SEC=2     # Throttle CoreGraphics window probe to keep overhead negligible
EN0_ACTIVE_BPS=8192         # >= 8 KB/s  -> en0 interactive/active
EN0_BULK_BPS=262144         # >= 256 KB/s -> en0 sustained bulk download
EN0_BUSY_HOLD_SEC=8         # Hold busy flag so awdl0 starvation does not mask en0 load
AWDL_TCP_SESSION_BPS=8192   # >= 8 KB/s on awdl0/:8770 unicast TCP sockets -> real transfer
AWDL_SESSION_BPS=131072     # >= 128 KB/s AND >= 80 pps fallback (filters 12-28KB/s mDNS bursts)
AWDL_SESSION_PPS=80         # Combined with AWDL_SESSION_BPS to prevent false positives
COOLDOWN_BASE_SEC=10        # Brief backoff after fruitless background awdl0 wakeup
COOLDOWN_MAX_SEC=45         # Cap backoff so real AirDrop attempts stay responsive
MAX_LOG_LINES=200

sanitize_uint() {
  case "\$1" in
    ''|*[!0-9]*) printf '0' ;;
    *) printf '%s' "\$1" ;;
  esac
}

log_event() {
  ts="\$(date '+%Y-%m-%d %H:%M:%S')"
  printf '%s %s\n' "\$ts" "\$1" >> "\$LOG_FILE" 2>/dev/null || true
  if [ -f "\$LOG_FILE" ]; then
    lines="\$(wc -l < "\$LOG_FILE" 2>/dev/null | tr -d ' ')"
    lines="\$(sanitize_uint "\$lines")"
    if [ "\$lines" -gt "\$MAX_LOG_LINES" ]; then
      tail -n 120 "\$LOG_FILE" > "\${LOG_FILE}.tmp" 2>/dev/null && mv -f "\${LOG_FILE}.tmp" "\$LOG_FILE" 2>/dev/null || true
    fi
  fi
}

read_if_bytes() {
  val="\$(netstat -I "\$1" -b -n 2>/dev/null | awk '
    \$3 ~ /^<Link#/ && NF >= 10 {
      ib = \$(NF - 4)
      ob = \$(NF - 1)
      if (ib ~ /^[0-9]+\$/ && ob ~ /^[0-9]+\$/) {
        print ib + ob
        exit
      }
    }
  ')"
  sanitize_uint "\$val"
}

read_airlink_data_pkts() {
  val="\$(ioreg -r -c Sm8750AirLinkInterface -d 1 2>/dev/null | awk '
    /Sm8750AirLinkDatapath/ {
      tx = 0; rx = 0
      if (match(\$0, /tx=[0-9]+/)) tx = substr(\$0, RSTART + 3, RLENGTH - 3) + 0
      if (match(\$0, /rx=[0-9]+/)) rx = substr(\$0, RSTART + 3, RLENGTH - 3) + 0
      print tx + rx
      exit
    }
  ')"
  sanitize_uint "\$val"
}

is_awdl_up() {
  ifconfig awdl0 2>/dev/null | head -n 1 | grep -q "<UP,"
}

get_awdl_ipv6_prefix() {
  ifconfig awdl0 2>/dev/null | awk '
    /inet6 fe80::/ {
      addr = \$2
      sub(/%.*/, "", addr)
      n = split(addr, a, ":")
      if (n >= 4) {
        printf "%s:%s:%s:%s:", a[1], a[2], a[3], a[4]
      }
      exit
    }
  '
}

# Prints "<sock_count> <total_tcp_bytes>" for active unicast TCP sockets on awdl0
# (or AirDrop port 8770). On macOS 27, netstat -an -f inet6 truncates "%awdl0",
# so match the awdl0 link-local IPv6 prefix or ".8770" and read rxbytes+txbytes
# from netstat -anv -f inet6 -p tcp.
read_awdl_tcp_state() {
  pfx="\$(get_awdl_ipv6_prefix)"
  res="\$(netstat -anv -f inet6 -p tcp 2>/dev/null | awk -v pfx="\$pfx" '
    \$1 ~ /^tcp/ &&
    \$6 ~ /^(ESTABLISHED|SYN_SENT|SYN_RCVD|CLOSE_WAIT)\$/ {
      is_awdl = 0
      if (pfx != "" && (index(\$4, pfx) == 1 || index(\$5, pfx) == 1)) is_awdl = 1
      if (\$4 ~ /\.8770\$/ || \$5 ~ /\.8770\$/) is_awdl = 1
      if (is_awdl) {
        cnt++
        rx = (\$7 ~ /^[0-9]+\$/) ? (\$7 + 0) : 0
        tx = (\$8 ~ /^[0-9]+\$/) ? (\$8 + 0) : 0
        bytes += rx + tx
      }
    }
    END { printf "%d %d\n", cnt + 0, bytes + 0 }
  ')"
  if [ -n "\$res" ]; then
    printf '%s' "\$res"
  else
    printf '0 0'
  fi
}

get_active_console_user() {
  cu="\$(stat -f '%Su' /dev/console 2>/dev/null || echo "")"
  case "\$cu" in
    ""|root|loginwindow|_windowserver) printf '' ;;
    *) printf '%s' "\$cu" ;;
  esac
}

# Detect onscreen Share Sheet AirDrop.appex or AirDropUI windows via CoreGraphics.
# Zero TCC Automation prompts (unlike osascript -> Finder, which blocks in LaunchDaemon)
# and ignores idle background-resident AirDrop.appex / AirDropUI processes with 0 windows.
has_airdrop_share_ui() {
  pids="\$(pgrep -f 'AirDrop\.appex/Contents/MacOS/AirDrop|AirDropUI\.app/Contents/MacOS/AirDropUI' 2>/dev/null | tr '\n' ',' | sed 's/,\$//')"
  [ -n "\$pids" ] || return 1
  cu="\$(get_active_console_user)"
  [ -n "\$cu" ] || return 1
  cuid="\$(id -u "\$cu" 2>/dev/null || echo "")"
  [ -n "\$cuid" ] || return 1
  launchctl asuser "\$cuid" sudo -u "\$cu" /usr/bin/python3 - "\$pids" 2>/dev/null <<'PY'
import ctypes, sys
from ctypes import c_void_p, c_uint32, c_int64, c_char_p, c_long, byref

targets = {int(x) for x in sys.argv[1].split(',') if x.isdigit()}
if not targets:
    sys.exit(1)

cg = ctypes.CDLL('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
cf = ctypes.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
cg.CGWindowListCopyWindowInfo.argtypes = [c_uint32, c_uint32]
cg.CGWindowListCopyWindowInfo.restype = c_void_p
cf.CFArrayGetCount.argtypes = [c_void_p]
cf.CFArrayGetCount.restype = c_long
cf.CFArrayGetValueAtIndex.argtypes = [c_void_p, c_long]
cf.CFArrayGetValueAtIndex.restype = c_void_p
cf.CFDictionaryGetValue.argtypes = [c_void_p, c_void_p]
cf.CFDictionaryGetValue.restype = c_void_p
cf.CFStringCreateWithCString.argtypes = [c_void_p, c_char_p, c_uint32]
cf.CFStringCreateWithCString.restype = c_void_p
cf.CFNumberGetValue.argtypes = [c_void_p, c_long, c_void_p]
cf.CFNumberGetValue.restype = ctypes.c_bool
cf.CFRelease.argtypes = [c_void_p]

kPID = cf.CFStringCreateWithCString(None, b'kCGWindowOwnerPID', 0x08000100)
arr = cg.CGWindowListCopyWindowInfo(1, 0) # kCGWindowListOptionOnScreenOnly
found = False
if arr:
    n = cf.CFArrayGetCount(arr)
    out = c_int64()
    for i in range(n):
        d = cf.CFArrayGetValueAtIndex(arr, i)
        v = cf.CFDictionaryGetValue(d, kPID)
        if v and cf.CFNumberGetValue(v, 4, byref(out)) and out.value in targets:
            found = True
            break
    cf.CFRelease(arr)
if kPID:
    cf.CFRelease(kPID)
sys.exit(0 if found else 1)
PY
}

read_boost_until() {
  if [ -f "\$BOOST_FILE" ]; then
    raw="\$(head -n 1 "\$BOOST_FILE" 2>/dev/null | tr -d ' \t\r\n')"
    sanitize_uint "\$raw"
  else
    printf '0'
  fi
}

write_state() {
  ts="\$(date '+%Y-%m-%d %H:%M:%S')"
  printf 'state=%s awdl=%s wifi_ps=%s en0_bps=%s awdl_bps=%s awdl_pps=%s awdl_tcp_bps=%s sess_sock=%s ui=%s hold_rem=%s disc_rem=%s cooldown_rem=%s updated="%s"\n' \
    "\$1" "\$2" "\$3" "\$4" "\$5" "\$6" "\$7" "\$8" "\$9" "\${10}" "\${11}" "\${12}" "\$ts" > "\$STATE_FILE" 2>/dev/null || true
}

# Initial setup: AirDrop-ready by default (awdl0 UP so Mac always sees Y700 and
# Finder AirDrop never stalls); en0 sustained bulk downloads automatically preempt
# awdl0 DOWN (STA_BOOST) and restore awdl0 UP once bulk download finishes.
cur_ps="\$(sysctl -n machdep.sm8750_wifi_ps 2>/dev/null || printf 'na')"
if [ "\$cur_ps" != "\$TARGET_WIFI_PS" ] && [ "\$cur_ps" != "na" ]; then
  sysctl -w "machdep.sm8750_wifi_ps=\$TARGET_WIFI_PS" >/dev/null 2>&1 || true
fi
if ! is_awdl_up; then
  ifconfig awdl0 up >/dev/null 2>&1 || true
fi

state="AIRDROP_READY"
prev_state=""
prev_ts="\$(date +%s)"
prev_en0_bytes="\$(read_if_bytes en0)"
prev_awdl_bytes="\$(read_if_bytes awdl0)"
prev_airlink_pkts="\$(read_airlink_data_pkts)"
prev_awdl_tcp_cnt=0
prev_awdl_tcp_bytes=0

en0_active_until=0
en0_bulk_until=0
session_hold_until=0
discovery_until=0
cooldown_until=0
fruitless_streak=0
last_state_write=0
last_ui_check=0
share_ui=0
airdrop_ui=0
prev_ui_open=0

log_event "daemon started (state=AIRDROP_READY, wifi_ps=\${TARGET_WIFI_PS}, hold=\${SESSION_HOLD_SEC}s, tcp_bps=\${AWDL_TCP_SESSION_BPS}, awdl_bps=\${AWDL_SESSION_BPS}, awdl_pps=\${AWDL_SESSION_PPS})"

while true; do
  now="\$(date +%s)"
  dt=\$((now - prev_ts))
  [ "\$dt" -lt 1 ] && dt=1

  wifi_ps="\$(sysctl -n machdep.sm8750_wifi_ps 2>/dev/null || printf 'na')"

  cur_en0_bytes="\$(read_if_bytes en0)"
  if [ "\$cur_en0_bytes" -ge "\$prev_en0_bytes" ]; then
    en0_bps=\$(((cur_en0_bytes - prev_en0_bytes) / dt))
  else
    en0_bps=0
  fi
  prev_en0_bytes="\$cur_en0_bytes"

  if [ "\$en0_bps" -ge "\$EN0_BULK_BPS" ]; then
    en0_bulk_until=\$((now + EN0_BUSY_HOLD_SEC))
    en0_active_until=\$((now + EN0_BUSY_HOLD_SEC))
  elif [ "\$en0_bps" -ge "\$EN0_ACTIVE_BPS" ]; then
    en0_active_until=\$((now + EN0_BUSY_HOLD_SEC))
  fi

  en0_bulk=0
  en0_active=0
  [ "\$now" -lt "\$en0_bulk_until" ] && en0_bulk=1
  [ "\$now" -lt "\$en0_active_until" ] && en0_active=1

  manual_allow=0
  [ -f "\$ALLOW_FILE" ] && manual_allow=1

  boost_until="\$(read_boost_until)"
  manual_boost=0
  if [ "\$boost_until" -gt "\$now" ]; then
    manual_boost=1
  elif [ -f "\$BOOST_FILE" ]; then
    rm -f "\$BOOST_FILE" 2>/dev/null || true
  fi

  if [ \$((now - last_ui_check)) -ge "\$UI_CHECK_INTERVAL_SEC" ]; then
    share_ui=0
    if has_airdrop_share_ui; then
      share_ui=1
    fi
    last_ui_check="\$now"
  fi
  airdrop_ui="\$share_ui"

  awdl_up=0
  if is_awdl_up; then
    awdl_up=1
  fi

  awdl_bps=0
  awdl_pps=0
  awdl_tcp_bps=0
  sess_sock=0
  sess_active=0

  if [ "\$awdl_up" -eq 1 ]; then
    cur_awdl_bytes="\$(read_if_bytes awdl0)"
    if [ "\$cur_awdl_bytes" -ge "\$prev_awdl_bytes" ]; then
      awdl_bps=\$(((cur_awdl_bytes - prev_awdl_bytes) / dt))
    fi
    prev_awdl_bytes="\$cur_awdl_bytes"

    cur_airlink_pkts="\$(read_airlink_data_pkts)"
    if [ "\$cur_airlink_pkts" -ge "\$prev_airlink_pkts" ]; then
      awdl_pps=\$(((cur_airlink_pkts - prev_airlink_pkts) / dt))
    fi
    prev_airlink_pkts="\$cur_airlink_pkts"

    tcp_state="\$(read_awdl_tcp_state)"
    cur_awdl_tcp_cnt="\$(printf '%s' "\$tcp_state" | awk '{print \$1}')"
    cur_awdl_tcp_bytes="\$(printf '%s' "\$tcp_state" | awk '{print \$2}')"
    cur_awdl_tcp_cnt="\$(sanitize_uint "\$cur_awdl_tcp_cnt")"
    cur_awdl_tcp_bytes="\$(sanitize_uint "\$cur_awdl_tcp_bytes")"

    if [ "\$cur_awdl_tcp_cnt" -gt 0 ]; then
      sess_sock=1
      sess_active=1
      if [ "\$prev_awdl_tcp_cnt" -gt 0 ] && [ "\$cur_awdl_tcp_cnt" -eq "\$prev_awdl_tcp_cnt" ] && [ "\$cur_awdl_tcp_bytes" -ge "\$prev_awdl_tcp_bytes" ]; then
        awdl_tcp_bps=\$(((cur_awdl_tcp_bytes - prev_awdl_tcp_bytes) / dt))
      fi
    fi
    prev_awdl_tcp_cnt="\$cur_awdl_tcp_cnt"
    prev_awdl_tcp_bytes="\$cur_awdl_tcp_bytes"

    if [ "\$awdl_tcp_bps" -ge "\$AWDL_TCP_SESSION_BPS" ]; then
      sess_active=1
    elif [ "\$awdl_bps" -ge "\$AWDL_SESSION_BPS" ] && [ "\$awdl_pps" -ge "\$AWDL_SESSION_PPS" ]; then
      sess_active=1
    fi
  else
    prev_awdl_bytes="\$(read_if_bytes awdl0)"
    prev_airlink_pkts="\$(read_airlink_data_pkts)"
    prev_awdl_tcp_cnt=0
    prev_awdl_tcp_bytes=0
  fi

  prev_ts="\$now"

  if [ "\$manual_allow" -eq 1 ]; then
    state="MANUAL_ALLOW"
    if [ "\$awdl_up" -eq 0 ]; then
      ifconfig awdl0 up >/dev/null 2>&1 || true
      awdl_up=1
    fi
    fruitless_streak=0
    cooldown_until=0
  elif [ "\$sess_active" -eq 1 ]; then
    if [ "\$state" != "AIRDROP_SESSION" ]; then
      log_event "enter AIRDROP_SESSION (sock=\${sess_sock} tcp_bps=\${awdl_tcp_bps} awdl_bps=\${awdl_bps} awdl_pps=\${awdl_pps} en0_bps=\${en0_bps})"
    fi
    state="AIRDROP_SESSION"
    session_hold_until=\$((now + SESSION_HOLD_SEC))
    fruitless_streak=0
    cooldown_until=0
  elif [ "\$state" = "AIRDROP_SESSION" ]; then
    if [ "\$now" -ge "\$session_hold_until" ]; then
      if [ "\$en0_bulk" -eq 1 ] && [ "\$airdrop_ui" -eq 0 ] && [ "\$manual_boost" -eq 0 ]; then
        log_event "AIRDROP_SESSION idle for \${SESSION_HOLD_SEC}s & en0 bulk -> STA_BOOST (awdl0 down)"
        state="STA_BOOST"
        if [ "\$awdl_up" -eq 1 ]; then
          ifconfig awdl0 down >/dev/null 2>&1 || true
          awdl_up=0
        fi
      else
        log_event "AIRDROP_SESSION idle for \${SESSION_HOLD_SEC}s -> AIRDROP_READY (awdl0 up)"
        state="AIRDROP_READY"
      fi
    fi
  elif [ "\$manual_boost" -eq 1 ] || [ "\$airdrop_ui" -eq 1 ]; then
    if [ "\$awdl_up" -eq 0 ]; then
      ifconfig awdl0 up >/dev/null 2>&1 || true
      awdl_up=1
    fi
    if [ "\$state" != "AIRDROP_DISCOVERY" ]; then
      log_event "enter AIRDROP_DISCOVERY (trigger: manual=\${manual_boost} share_ui=\${share_ui})"
    fi
    state="AIRDROP_DISCOVERY"
  elif [ "\$en0_bulk" -eq 1 ]; then
    if [ "\$state" != "STA_BOOST" ]; then
      log_event "en0 bulk traffic (\${en0_bps} B/s) -> STA_BOOST (awdl0 down)"
    fi
    if [ "\$awdl_up" -eq 1 ]; then
      ifconfig awdl0 down >/dev/null 2>&1 || true
      awdl_up=0
    fi
    state="STA_BOOST"
  else
    if [ "\$awdl_up" -eq 0 ]; then
      ifconfig awdl0 up >/dev/null 2>&1 || true
      awdl_up=1
      if [ "\$state" = "STA_BOOST" ]; then
        log_event "en0 bulk finished -> AIRDROP_READY (awdl0 up)"
      fi
    fi
    state="AIRDROP_READY"
  fi

  prev_ui_open="\$airdrop_ui"

  # Disable Wi-Fi power-save dozing during active AirDrop or bulk en0 transfers
  # to eliminate 200ms-500ms DTIM RTT spikes; restore TARGET_WIFI_PS when idle.
  want_ps="\$TARGET_WIFI_PS"
  if [ "\$state" = "AIRDROP_SESSION" ] || [ "\$state" = "STA_BOOST" ]; then
    want_ps=0
  fi
  if [ "\$wifi_ps" != "\$want_ps" ] && [ "\$wifi_ps" != "na" ]; then
    sysctl -w "machdep.sm8750_wifi_ps=\$want_ps" >/dev/null 2>&1 || true
    wifi_ps="\$want_ps"
  fi

  hold_rem=0
  [ "\$session_hold_until" -gt "\$now" ] && hold_rem=\$((session_hold_until - now))
  disc_rem=0
  [ "\$discovery_until" -gt "\$now" ] && disc_rem=\$((discovery_until - now))
  cd_rem=0
  [ "\$cooldown_until" -gt "\$now" ] && cd_rem=\$((cooldown_until - now))

  awdl_str="DOWN"
  [ "\$awdl_up" -eq 1 ] && awdl_str="UP"

  if [ "\$state" != "\$prev_state" ] || [ \$((now - last_state_write)) -ge 6 ]; then
    write_state "\$state" "\$awdl_str" "\$wifi_ps" "\$en0_bps" "\$awdl_bps" "\$awdl_pps" "\$awdl_tcp_bps" "\$sess_sock" "\$airdrop_ui" "\$hold_rem" "\$disc_rem" "\$cd_rem"
    prev_state="\$state"
    last_state_write="\$now"
  fi

  if [ "\$state" = "AIRDROP_READY" ] || [ "\$state" = "STA_BOOST" ]; then
    sleep "\$POLL_IDLE_SEC"
  else
    sleep "\$POLL_ACTIVE_SEC"
  fi
done
EOS
  chmod 755 "$DAEMON_SCRIPT"
  chown root:wheel "$DAEMON_SCRIPT"

  echo "==> [2/4] 写入 LaunchDaemon: $PLIST_PATH"
  cat > "$PLIST_PATH" <<EOP
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${DAEMON_SCRIPT}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
</dict>
</plist>
EOP
  chmod 644 "$PLIST_PATH"
  chown root:wheel "$PLIST_PATH"

  echo "==> [3/4] 应用 AirDrop 免配对码配置并启动共存守护"
  rm -f /tmp/allow_awdl "$BOOST_FILE"
  apply_airdrop_prefs
  sysctl -w "machdep.sm8750_wifi_ps=${target_ps}" >/dev/null 2>&1 || true

  launchctl bootout "system/${LABEL}" 2>/dev/null || true
  launchctl bootstrap system "$PLIST_PATH"
  sleep 1

  echo "==> [4/4] 校验运行状态"
  cmd_status
  echo "安装完成！已关闭 AirDrop 6 位配对码并启用 Wi-Fi/AirDrop 动态共存守护（wifi_ps=${target_ps}）。"
}

cmd_airdrop() {
  require_root airdrop
  local dur="${1:-60}"
  case "$dur" in
    ''|*[!0-9]*)
      echo "参数错误：秒数必须为正整数，例如：sudo $0 airdrop 60" >&2
      exit 1
      ;;
  esac
  if [ "$dur" -lt 5 ] || [ "$dur" -gt 600 ]; then
    echo "建议秒数范围在 5~600 之间（默认 60 秒）。" >&2
    exit 1
  fi
  local now
  now="$(date +%s)"
  echo $((now + dur)) > "$BOOST_FILE"
  ifconfig awdl0 up >/dev/null 2>&1 || true
  echo "已开启 AirDrop 发现窗口（${dur} 秒），检测到文件传输将自动续期并在传完 8 秒后切回 en0 优先。"
}

cmd_status() {
  echo "--- AirDrop 配对码配置 ---"
  printf "系统级 PINPairingAirDrop: "
  defaults read "$SHARING_PREF" PINPairingAirDrop 2>&1 || true
  echo "--- LaunchDaemon 状态 ---"
  launchctl print "system/${LABEL}" 2>/dev/null | grep -E "state =|pid =" | head -n 4 || echo "服务 ${LABEL} 未运行"
  echo "--- 共存调度器快照 ---"
  if [ -f "$STATE_FILE" ]; then
    cat "$STATE_FILE"
  else
    echo "尚无状态快照（$STATE_FILE）"
  fi
  echo "--- Wi-Fi 省电 & awdl0 状态 ---"
  sysctl machdep.sm8750_wifi_ps 2>/dev/null || echo "machdep.sm8750_wifi_ps 不可用"
  local awdl_line
  awdl_line="$(ifconfig awdl0 2>/dev/null | head -n 1 || true)"
  if [ -n "$awdl_line" ]; then
    echo "$awdl_line"
  else
    echo "未找到 awdl0"
  fi
  if [ -f "$LOG_FILE" ]; then
    echo "--- 最近调度日志（最新 8 条）---"
    tail -n 8 "$LOG_FILE"
  fi
}

cmd_uninstall() {
  require_root uninstall
  echo "==> 停止并移除 ${LABEL}..."
  launchctl bootout "system/${LABEL}" 2>/dev/null || true
  rm -f "$PLIST_PATH" "$DAEMON_SCRIPT" "$STATE_FILE" "$LOG_FILE" "${LOG_FILE}.tmp" "$BOOST_FILE" /tmp/allow_awdl
  echo "==> 恢复系统默认 AirDrop 配对码配置并重启 sharingd/rapportd..."
  defaults delete "$SHARING_PREF" PINPairingAirDrop 2>/dev/null || true
  local cuser
  cuser="$(get_console_user)"
  if [ -n "$cuser" ] && [ "$cuser" != "root" ] && [ "$cuser" != "loginwindow" ]; then
    sudo -u "$cuser" defaults delete com.apple.Sharing PINPairingAirDrop 2>/dev/null || true
  fi
  killall sharingd rapportd 2>/dev/null || true
  ifconfig awdl0 up >/dev/null 2>&1 || true
  sysctl -w machdep.sm8750_wifi_ps=1 >/dev/null 2>&1 || true
  echo "已卸载并恢复系统默认状态。"
}

ACTION="${1:-install}"
case "$ACTION" in
  install)   cmd_install "${2:-}" ;;
  status)    cmd_status ;;
  airdrop)   cmd_airdrop "${2:-60}" ;;
  uninstall) cmd_uninstall ;;
  *)
    echo "用法: sudo $0 [install [--ps0]|status|airdrop [秒数]|uninstall]" >&2
    exit 1
    ;;
esac
