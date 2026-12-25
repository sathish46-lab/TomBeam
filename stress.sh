#!/usr/bin/env bash
# Usage: tools/stress.sh wifi [rounds]
# Start sharing first so the picture shows on the Mac. Phone plugged in with USB debugging.
set -u
ADB="$(command -v adb || echo "$HOME/Library/Android/sdk/platform-tools/adb")"
MODE="${1:-wifi}"
ROUNDS="${2:-10}"

mac_fps() {
  log show --last 15s --info --debug --predicate 'subsystem == "com.mirroring.macos"' 2>/dev/null \
    | grep -oE 'fps=[0-9]+' | tail -1 | cut -d= -f2
}
crashes() { "$ADB" logcat -b crash -d 2>/dev/null | grep -c 'backtrace:'; }

"$ADB" devices | grep -qw device || { echo "No phone found (adb devices)"; exit 2; }
[ "$MODE" = "wifi" ] || { echo "Only 'wifi' is supported"; exit 2; }

"$ADB" logcat -b crash -c
pass=0
printf "round | crashes | mac_fps | result\n"
for i in $(seq 1 "$ROUNDS"); do
  "$ADB" shell svc wifi disable; sleep 8
  "$ADB" shell svc wifi enable;  sleep 25
  c=$(crashes); f=$(mac_fps); f=${f:-none}
  if [ "$c" -eq 0 ] && [ "$f" != "none" ] && [ "$f" -gt 0 ] 2>/dev/null; then r=PASS; pass=$((pass+1)); else r=FAIL; fi
  printf "%5s | %7s | %7s | %s\n" "$i" "$c" "$f" "$r"
done
echo "passed $pass of $ROUNDS"
[ "$pass" -eq "$ROUNDS" ]
