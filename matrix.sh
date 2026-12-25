#!/usr/bin/env bash
# Usage: ./matrix.sh [all|release|wifi|usb|both|quality|preflight|kill|soak] [rounds_or_minutes]
# Needs: phone plugged in (USB debugging), debug APK installed, Mac app running.
# Steps that need a person say so; without a terminal they are reported NOT RUN.
set -u
cd "$(dirname "$0")"
ADB="$(command -v adb || echo "$HOME/Library/Android/sdk/platform-tools/adb")"
GROUP="${1:-all}"; N="${2:-10}"
RCV="com.mirroring.android/.debug.TestControlReceiver"
PKG="com.mirroring.android"
OUT="docs/matrix-results.md"
MARK="$(mktemp)"
RESULTS=()

add() { RESULTS+=("$1|$2|$3"); printf '%-28s %-9s %s\n' "$1" "$2" "$3"; }
ask() { [ -t 0 ] || return 1; printf '\n>>> %s\n    Press Enter when done... ' "$1"; read -r _; }

tap_text() { # $1 = text, $2 = seconds to keep retrying (default 15)
  local text="$1" wait="${2:-15}" end xy
  end=$((SECONDS + wait))
  while [ "$SECONDS" -lt "$end" ]; do
    "$ADB" shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
    xy=$("$ADB" exec-out cat /sdcard/ui.xml 2>/dev/null | python3 tools/uitap.py "$text" --contains)
    if [ -n "$xy" ]; then "$ADB" shell input tap $xy; return 0; fi
    sleep 2
  done
  return 1
}

stop_share() {
  tap_text "Stop sharing" 8 && return 0
  return 1
}

snap_phone() {
  [ -n "${AUTOTEST_SHOT_DIR:-}" ] || return 0
  mkdir -p "$AUTOTEST_SHOT_DIR"
  "$ADB" exec-out screencap -p > "$AUTOTEST_SHOT_DIR/$1.png" 2>/dev/null || true
}

mac_line() { log show --last 8s --info --debug --predicate 'subsystem == "com.mirroring.macos" AND category == "TestState"' 2>/dev/null | grep TESTSTATE | tail -1; }
getf() { printf '%s' "$1" | grep -oE "(^| )$2=[^ ]+" | head -1 | sed 's/.*=//'; }
mac() { getf "$(mac_line)" "$1"; }
num() { case "${1:-}" in ''|*[!0-9]*) echo 0;; *) echo "$1";; esac; }

bcast() { local c="$1"; shift; "$ADB" shell am broadcast -n "$RCV" --es cmd "$c" "$@" 2>&1 | grep -q 'result=1'; }
pq() { "$ADB" logcat -b main -c; bcast query || return 1; sleep 1; "$ADB" logcat -b main -d -s MirroringTest:I 2>/dev/null | grep TESTSTATE | tail -1; }
set_mode() { bcast set_mode --es mode "$1"; }
set_quality() { bcast set_quality --es res "$1" --ei fps "$2"; }
last_addr() { "$ADB" logcat -d 2>/dev/null | grep 'TLS connecting to' | tail -1 | grep -oE '[0-9.]+:[0-9]+' | tail -1; }
phone_crashes() { "$ADB" logcat -b crash -d 2>/dev/null | grep -c 'backtrace:'; }
mac_crashes() { find "$HOME/Library/Logs/DiagnosticReports" -name 'Mirroring*.ips' -newer "$MARK" 2>/dev/null | wc -l | tr -d ' '; }

wait_live() {
  local end=$((SECONDS + $1)) s f
  while [ "$SECONDS" -lt "$end" ]; do
    s=$(mac state); f=$(num "$(mac fps)")
    if [ "$s" = receiving ] && [ "$f" -gt 0 ]; then return 0; fi
    sleep 2
  done
  return 1
}
usb_built() { set_mode usb; }
wifi_only_link() { "$ADB" reverse --remove-all >/dev/null 2>&1; "$ADB" shell svc wifi enable; sleep 3; }
usb_link() { "$ADB" reverse tcp:18080 tcp:18080 >/dev/null 2>&1; }
start_share() { # $1 = test name
  "$ADB" logcat -b main -c
  tap_text "Start sharing" 15 || { add "$1" "NOT RUN" "could not find Start sharing button"; return 1; }
  sleep 1
  tap_text "Share screen" 10 || true
  sleep 1
  tap_text "Start now" 4 || true
  sleep 1
  tap_text "Allow" 4 || true
  sleep 1
  return 0
}

t_release() {
  [ -f dist/Mirroring.apk ] || { add release_clean "NOT RUN" "dist/Mirroring.apk missing"; return; }
  local c; c=$(unzip -p dist/Mirroring.apk 'classes*.dex' 2>/dev/null | grep -c TestControlReceiver)
  if [ "$c" -eq 0 ]; then add release_clean PASS "no test receiver in release APK"
  else add release_clean FAIL "test receiver found in release APK"; fi
}

t_wifi() {
  wifi_only_link
  set_mode wifi || { add wifi_only_stream "NOT BUILT" "no mode control"; add wifi_recovery "NOT BUILT" "no mode control"; return; }
  start_share wifi_only_stream || return
  if wait_live 25; then
    snap_phone phone-during-sharing
    local a m; a=$(last_addr); m=$(mac mode)
    if [ "$m" = wifi ] && [ -n "$a" ] && [ "${a%%:*}" != 127.0.0.1 ]; then add wifi_only_stream PASS "mode=$m addr=$a"
    else add wifi_only_stream FAIL "mode=$m addr=${a:-none}"; fi
  else add wifi_only_stream FAIL "no frames in 25 s"; return; fi
  "$ADB" logcat -b crash -c; : > "$MARK"
  local pass=0 i
  for i in $(seq 1 "$N"); do
    "$ADB" shell svc wifi disable; sleep 8
    "$ADB" shell svc wifi enable
    if wait_live 40 && [ "$(phone_crashes)" -eq 0 ]; then pass=$((pass+1)); fi
  done
  if [ "$pass" -eq "$N" ] && [ "$(mac_crashes)" -eq 0 ]; then add wifi_recovery PASS "$pass/$N"
  else add wifi_recovery FAIL "$pass/$N, phone crashes=$(phone_crashes), mac crashes=$(mac_crashes)"; fi
}

t_usb() {
  usb_link
  usb_built || { add usb_only_stream "NOT BUILT" "USB media path not implemented"; return; }
  "$ADB" shell svc wifi disable; sleep 3
  start_share usb_only_stream || { "$ADB" shell svc wifi enable; return; }
  if wait_live 25 && [ "$(mac mode)" = usb ]; then add usb_only_stream PASS "phone Wi-Fi off, mode=usb"
  else add usb_only_stream FAIL "mode=$(mac mode) state=$(mac state)"; fi
  "$ADB" shell svc wifi enable
}

t_both() {
  usb_link; "$ADB" shell svc wifi enable; sleep 3
  usb_built || { add both_prefers_usb "NOT BUILT" "USB media path not implemented"; add wifi_only_ignores_usb "NOT BUILT" "needs mode control"; return; }
  set_mode auto
  start_share both_prefers_usb || return
  if wait_live 25 && [ "$(mac mode)" = usb ]; then
    "$ADB" shell svc wifi disable
    local ok=1 k; for k in 1 2 3; do sleep 4; [ "$(mac state)" = receiving ] && [ "$(num "$(mac fps)")" -gt 0 ] || ok=0; done
    "$ADB" shell svc wifi enable
    if [ "$ok" -eq 1 ]; then add both_prefers_usb PASS "USB kept streaming with Wi-Fi off"; else add both_prefers_usb FAIL "stream dropped when Wi-Fi went off"; fi
  else add both_prefers_usb FAIL "mode=$(mac mode) (expected usb)"; fi
  set_mode wifi
  start_share wifi_only_ignores_usb || return
  if wait_live 25 && [ "$(mac mode)" = wifi ] && [ "$(last_addr | cut -d: -f1)" != 127.0.0.1 ]; then add wifi_only_ignores_usb PASS "cable in, Wi-Fi mode kept"
  else add wifi_only_ignores_usb FAIL "mode=$(mac mode) addr=$(last_addr)"; fi
}

t_quality() {
  set_quality native 30 || { add quality "NOT BUILT" "no quality control"; return; }
  wait_live 5 || start_share quality || return
  wait_live 25 || { add quality FAIL "no frames"; return; }
  ( while :; do "$ADB" shell input swipe 500 1400 500 800 300 >/dev/null 2>&1; sleep 1; done ) &
  local swipe_pid=$!
  local nat sess s W H short exp r bad=0 notes=""
  sleep 5; s=$(mac size); W=${s%x*}; H=${s#*x}; nat=$(( W < H ? W : H )); sess=$(mac session)
  for r in 480 720 1080; do
    set_quality "$r" 30; sleep 6; s=$(mac size); W=${s%x*}; H=${s#*x}; short=$(( W < H ? W : H ))
    exp=$(( r < nat ? r : nat )); local diff=$(( short > exp ? short - exp : exp - short ))
    if [ $((diff * 100)) -le $((exp * 4)) ] && [ "$(mac session)" = "$sess" ]; then notes="$notes ${r}p=ok"; else bad=1; notes="$notes ${r}p=BAD(${short})"; fi
  done
  for r in 15 30 60; do
    set_quality native "$r"; sleep 6; local f; f=$(num "$(mac fps)")
    if [ "$f" -gt 0 ] && [ "$f" -le $((r + 4)) ]; then notes="$notes ${r}fps=ok"; else bad=1; notes="$notes ${r}fps=BAD($f)"; fi
  done
  kill "$swipe_pid" 2>/dev/null || true
  if [ "$bad" -eq 0 ]; then add quality PASS "native=${nat}p;$notes"; else add quality FAIL "$notes"; fi
}

t_preflight() {
  pq >/dev/null || { add preflight "NOT BUILT" "no query control"; return; }
  pkill -x Mirroring; sleep 8
  local q st sh; q=$(pq); st=$(getf "$q" status); sh=$(getf "$q" share_enabled)
  if [ "$sh" = false ] && { [ "$st" = mac_not_running ] || [ "$st" = paired_offline ]; }; then add preflight_mac_closed PASS "status=$st"
  else add preflight_mac_closed FAIL "status=$st share_enabled=$sh"; fi
  open dist/Mirroring.app; local e=$((SECONDS+40)) ok=0
  while [ "$SECONDS" -lt "$e" ]; do q=$(pq); [ "$(getf "$q" status)" = connected ] && [ "$(getf "$q" share_enabled)" = true ] && { ok=1; break; }; sleep 3; done
  if [ "$ok" -eq 1 ]; then add preflight_mac_back PASS "connected, sharing enabled"; else add preflight_mac_back FAIL "never reached connected"; fi
  set_mode wifi; wifi_only_link; "$ADB" shell svc wifi disable; sleep 6
  q=$(pq); st=$(getf "$q" status); sh=$(getf "$q" share_enabled)
  if [ "$sh" = false ] && [ "$st" = wifi_not_connected ]; then add preflight_wifi_off PASS "status=$st"; else add preflight_wifi_off FAIL "status=$st share_enabled=$sh"; fi
  "$ADB" shell svc wifi enable
  add preflight_cable_usbdebug "NOT RUN" "manual: pull cable, turn USB debugging off, check the message"
}

t_kill() {
  set_mode wifi || { add kill_tests "NOT BUILT" "no mode control"; return; }
  : > "$MARK"; "$ADB" logcat -b crash -c
  start_share kill_phone_app || return
  wait_live 25 || { add kill_phone_app FAIL "no frames to begin with"; return; }
  "$ADB" shell am force-stop "$PKG"; sleep 10
  local s; s=$(mac state)
  if { [ "$s" = lost ] || [ "$s" = idle ]; } && [ "$(mac_crashes)" -eq 0 ]; then add kill_phone_app PASS "mac state=$s, no mac crash"
  else add kill_phone_app FAIL "mac state=$s mac crashes=$(mac_crashes)"; fi
  "$ADB" shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1
  start_share kill_mac_app || return
  wait_live 25 || { add kill_mac_app FAIL "no frames to begin with"; return; }
  pkill -x Mirroring; sleep 10
  local q sh alive; q=$(pq); sh=$(getf "$q" sharing); alive=$("$ADB" shell pidof "$PKG")
  if [ -n "$alive" ] && [ "$(phone_crashes)" -eq 0 ] && { [ "$sh" = false ] || [ "$sh" = reconnecting ]; }; then add kill_mac_app PASS "phone alive, sharing=$sh"
  else add kill_mac_app FAIL "alive=${alive:-no} sharing=$sh phone crashes=$(phone_crashes)"; fi
  open dist/Mirroring.app
}

t_soak() {
  wait_live 5 || start_share soak || return
  wait_live 25 || { add soak FAIL "no frames"; return; }
  "$ADB" logcat -b crash -c; : > "$MARK"
  local i bad=0; for i in $(seq 1 $((N * 2))); do sleep 30; wait_live 6 || bad=$((bad+1)); done
  if [ "$bad" -eq 0 ] && [ "$(phone_crashes)" -eq 0 ] && [ "$(mac_crashes)" -eq 0 ]; then add soak PASS "${N} min"; else add soak FAIL "bad samples=$bad"; fi
}

"$ADB" devices | grep -qw device || { echo "No phone found (adb devices)"; exit 2; }
if ! bcast query; then
  echo "NOTE: debug test control not found. Install dist/Mirroring-debug.apk (see TESTCONTRACT.md)."
fi
: > "$MARK"
case "$GROUP" in
  all) t_release; t_wifi; t_usb; t_both; t_quality; t_preflight; t_kill ;;
  release) t_release ;; wifi) t_wifi ;; usb) t_usb ;; both) t_both ;;
  quality) t_quality ;; preflight) t_preflight ;; kill) t_kill ;; soak) t_soak ;;
  *) echo "unknown group"; exit 2 ;;
esac

mkdir -p docs
{
  echo "# Matrix results ($(date '+%Y-%m-%d %H:%M'))"; echo
  echo "| test | result | notes |"; echo "|---|---|---|"
  for r in "${RESULTS[@]}"; do IFS='|' read -r a b c <<<"$r"; echo "| $a | $b | $c |"; done
} > "$OUT"
fails=0; for r in "${RESULTS[@]}"; do case "$r" in *"|FAIL|"*) fails=$((fails+1));; esac; done
echo; echo "Written to $OUT. FAIL count: $fails"
[ "$fails" -eq 0 ]
