#!/usr/bin/env bash
# Automated end-to-end test runner for Mirroring (Mac + Android over adb).
# Usage:
#   tools/autotest.sh --quick          (~5 min: release, wifi 3, quality, preflight)
#   tools/autotest.sh --full           (everything + soak 10 + unit tests)
#   tools/autotest.sh --group <name>   (one matrix.sh group)
# Writes docs/autotest-report.md and exits non-zero if any test is FAIL.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
ADB="${ADB:-$(command -v adb || echo "$HOME/Library/Android/sdk/platform-tools/adb")}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
if [ -z "${JAVA_HOME:-}" ] || [ ! -d "${JAVA_HOME:-}" ]; then
  JAVA_HOME="$(/usr/libexec/java_home -v 17 2>/dev/null || true)"
  [ -n "$JAVA_HOME" ] && export JAVA_HOME
fi
LOG_CMD="$(command -v log 2>/dev/null || echo /usr/bin/log)"
PKG="com.mirroring.android"
RCV="com.mirroring.android/.debug.TestControlReceiver"
OUT_DOC="docs/autotest-report.md"
SHOTS="docs/shots"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mirroring-autotest.XXXXXX")"
REVERSE_FILE="$WORK/reverse.list"
RESULTS=()
FAIL_DETAILS=()
MAC_SHOT_OK=0
ORIG_TIMEOUT=""
MODE_LABEL=""
CLEANED=0

usage() {
  echo "Usage: tools/autotest.sh --quick | --full | --group <release|wifi|usb|both|quality|preflight|kill|soak>"
}

QUICK=0
FULL=0
GROUP=""
if [ $# -eq 0 ]; then usage; exit 2; fi
while [ $# -gt 0 ]; do
  case "$1" in
    --quick) QUICK=1 ;;
    --full) FULL=1 ;;
    --group) shift; GROUP="${1:-}" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 2 ;;
  esac
  shift
done
if [ "$QUICK" -eq 0 ] && [ "$FULL" -eq 0 ] && [ -z "$GROUP" ]; then usage; exit 2; fi
if [ -n "$GROUP" ]; then
  case "$GROUP" in
    release|wifi|usb|both|quality|preflight|kill|soak) ;;
    *) echo "Unknown group: $GROUP" >&2; usage; exit 2 ;;
  esac
fi
[ "$QUICK" -eq 1 ] && MODE_LABEL="quick"
[ "$FULL" -eq 1 ] && MODE_LABEL="full"
[ -n "$GROUP" ] && MODE_LABEL="group:$GROUP"
[ -z "$MODE_LABEL" ] && MODE_LABEL="quick"

add_result() { RESULTS+=("$1|$2|$3"); printf '%-28s %-9s %s\n' "$1" "$2" "$3"; }
add_fail_detail() { FAIL_DETAILS+=("$1"); }

device_present() { "$ADB" devices 2>/dev/null | grep -qw device; }

stop_sharing_ui() {
  local i xy
  "$ADB" shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1 || true
  sleep 1
  for i in 1 2 3; do
    "$ADB" shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || return 0
    xy=$("$ADB" exec-out cat /sdcard/ui.xml 2>/dev/null | python3 "$ROOT/tools/uitap.py" "Stop sharing" --contains)
    [ -n "$xy" ] || return 0
    "$ADB" shell input tap $xy >/dev/null 2>&1
    sleep 2
  done
}

roots_cleanup() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1
  if device_present; then
    stop_sharing_ui
    "$ADB" shell svc wifi enable >/dev/null 2>&1 || true
    "$ADB" reverse --remove-all >/dev/null 2>&1 || true
    if [ -s "$REVERSE_FILE" ]; then
      while read -r _from _to; do
        [ -n "${_from:-}" ] && [ -n "${_to:-}" ] && "$ADB" reverse "$_from" "$_to" >/dev/null 2>&1 || true
      done < "$REVERSE_FILE"
    fi
    if [ -n "$ORIG_TIMEOUT" ] && [ "$ORIG_TIMEOUT" != "null" ]; then
      "$ADB" shell settings put system screen_off_timeout "$ORIG_TIMEOUT" >/dev/null 2>&1 || true
    fi
    "$ADB" shell svc power stayon false >/dev/null 2>&1 || true
  fi
  if ! pgrep -x Mirroring >/dev/null 2>&1; then
    open "$ROOT/dist/Mirroring.app" >/dev/null 2>&1 || true
  fi
}
trap roots_cleanup EXIT INT TERM

# ---- initial phone state for the restore trap ----
if ! device_present; then
  add_result "env_adb_device" FAIL "adb devices does not show a phone as device"
  # minimal report
  mkdir -p docs
  {
    echo "# Autotest report ($(date '+%Y-%m-%d %H:%M'))"; echo
    echo "## Environment"; echo
    echo "- git: \`$(git rev-parse --short HEAD 2>/dev/null)\`"
    echo "- mode: $MODE_LABEL"
    echo
    echo "## Results"; echo
    echo "| test | result | evidence |"; echo "|---|---|---|"
    echo "| env_adb_device | FAIL | adb devices does not show a phone as device |"
  } > "$OUT_DOC"
  echo "No phone found (adb devices)"; exit 1
fi

"$ADB" shell settings get system screen_off_timeout 2>/dev/null | tr -d '\r' > "$WORK/orig_timeout"
ORIG_TIMEOUT="$(cat "$WORK/orig_timeout")"
"$ADB" reverse --list 2>/dev/null | awk '{print $2, $3}' > "$REVERSE_FILE"

# ---- Step 0: environment ----
"$ADB" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
"$ADB" shell svc power stayon usb >/dev/null 2>&1 || true
"$ADB" shell input swipe 500 1800 500 600 >/dev/null 2>&1 || true
sleep 1
LOCKED=$("$ADB" shell dumpsys window 2>/dev/null | grep -E 'mDreamingLockscreen=true|mShowingLockscreen=true|isStatusBarKeyguard=true' | head -1)
if [ -n "$LOCKED" ]; then
  add_result "env_phone_unlocked" FAIL "phone is locked ($LOCKED); needs a person to unlock"
  # fall through to report/exit
  ADB_BLOCKED=1
else
  add_result "env_phone_unlocked" PASS "awake and unlocked"
  ADB_BLOCKED=0
fi

mkdir -p "$SHOTS" docs
if screencapture -x "$SHOTS/mac-start.png" >/dev/null 2>&1; then
  MAC_SHOT_OK=1
else
  MAC_SHOT_OK=0
fi

if [ "${ADB_BLOCKED:-0}" -eq 0 ]; then
  # Debug test control receiver (installed later too, but this checks the current build first).
  RECV_OUT="$("$ADB" shell am broadcast -n "$RCV" --es cmd set_mode --es mode wifi 2>&1)"
  if printf '%s' "$RECV_OUT" | grep -q 'result=1'; then
    add_result "env_debug_receiver" PASS "set_mode wifi result=1"
  else
    add_result "env_debug_receiver" FAIL "$(printf '%s' "$RECV_OUT" | tail -1)"
  fi
fi

# ---- builds and installs ----
BUILD_OK=0
if [ "${ADB_BLOCKED:-0}" -eq 0 ]; then
  BUILD_START="$(date +%s)"
  ./build.sh all > "$WORK/build.log" 2>&1
  BUILD_RC=$?
  BUILD_END="$(date +%s)"
  BUILD_SECS=$((BUILD_END - BUILD_START))
  if [ "$BUILD_RC" -eq 0 ] && [ -f dist/Mirroring.apk ] && [ -d dist/Mirroring.app ]; then
    add_result "build_release" PASS "build.sh all in ${BUILD_SECS}s"
  else
    add_result "build_release" FAIL "rc=$BUILD_RC: $(tail -3 "$WORK/build.log" | tr '\n' ' ')"
    add_fail_detail "build.sh all failed (rc=$BUILD_RC):"$'\n'"$(tail -15 "$WORK/build.log")"
  fi

  DBG_START="$(date +%s)"
  ./tools/build-debug.sh > "$WORK/build-debug.log" 2>&1
  DBG_RC=$?
  DBG_END="$(date +%s)"
  DBG_SECS=$((DBG_END - DBG_START))
  if [ "$DBG_RC" -eq 0 ] && [ -f dist/Mirroring-debug.apk ]; then
    add_result "build_debug" PASS "tools/build-debug.sh in ${DBG_SECS}s"
  else
    add_result "build_debug" FAIL "rc=$DBG_RC: $(tail -3 "$WORK/build-debug.log" | tr '\n' ' ')"
    add_fail_detail "tools/build-debug.sh failed (rc=$DBG_RC):"$'\n'"$(tail -15 "$WORK/build-debug.log")"
  fi

  if [ "$BUILD_RC" -eq 0 ] && [ "$DBG_RC" -eq 0 ]; then
    INST_OUT="$("$ADB" install -r dist/Mirroring.apk 2>&1)"
    IRC=$?
    INST2_OUT="$("$ADB" install -r dist/Mirroring-debug.apk 2>&1)"
    IRC2=$?
    if [ "$IRC" -eq 0 ] && [ "$IRC2" -eq 0 ]; then
      add_result "install_apks" PASS "release then debug installed"
      BUILD_OK=1
    else
      add_result "install_apks" FAIL "release_rc=$IRC debug_rc=$IRC2"
      add_fail_detail "adb install failed: release=$INST_OUT debug=$INST2_OUT"
    fi
  fi

  if [ "$BUILD_OK" -eq 1 ]; then
    # Pairing check (debuggable debug build, no secrets printed).
    if "$ADB" shell run-as "$PKG" cat shared_prefs/mirroring_pairing.xml 2>/dev/null | grep -q 'paired_devices'; then
      add_result "env_phone_paired" PASS "paired_devices present"
    else
      add_result "env_phone_paired" NOT RUN "not paired; needs a person to scan the QR"
      ADB_BLOCKED=1
    fi
  else
    ADB_BLOCKED=1
  fi
fi

# ---- launch Mac app and check TESTSTATE ----
if [ "${ADB_BLOCKED:-0}" -eq 0 ]; then
  pkill -x Mirroring >/dev/null 2>&1 || true
  sleep 1
  open dist/Mirroring.app
  "$ADB" shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1 || true
  sleep 2
  TS=""
  for _i in 1 2 3 4 5 6 7 8 9 10; do
    TS=$("$LOG_CMD" show --last 8s --info --debug --predicate 'subsystem == "com.mirroring.macos" AND category == "TestState"' 2>/dev/null | grep TESTSTATE | tail -1)
    [ -n "$TS" ] && break
    sleep 1
  done
  if [ -n "$TS" ]; then
    add_result "env_mac_teststate" PASS "$(printf '%s' "$TS" | sed 's/.*TESTSTATE/TESTSTATE/')"
  else
    add_result "env_mac_teststate" FAIL "no TESTSTATE log lines from Mac app"
    ADB_BLOCKED=1
  fi
fi

# ---- run matrix groups ----
RUN_ROUNDS() {
  local grp="$1" arg="${2:-}" log="$WORK/matrix-$1.log" out rc line t r e
  if [ -n "$arg" ]; then
    AUTOTEST_SHOT_DIR="$ROOT/$SHOTS" ./matrix.sh "$grp" "$arg" > "$log" 2>&1
  else
    AUTOTEST_SHOT_DIR="$ROOT/$SHOTS" ./matrix.sh "$grp" > "$log" 2>&1
  fi
  rc=$?
  out="$(cat "$log")"
  printf '%s\n' "$out"
  while IFS= read -r line; do
    if [[ "$line" =~ ^([a-zA-Z0-9_]+)[[:space:]]+(PASS|FAIL|NOT[[:space:]]BUILT|NOT[[:space:]]RUN)[[:space:]]*(.*)$ ]]; then
      t="${BASH_REMATCH[1]}"
      r="${BASH_REMATCH[2]}"
      e="${BASH_REMATCH[3]}"
      add_result "$t" "$r" "$e"
      if [ "$r" = "FAIL" ]; then
        add_fail_detail "[$grp] $t FAIL: $e"
        add_fail_detail "$(grep -E 'FAIL|ERROR|Exception|No frames|crashes' "$log" | tail -5)"
        add_fail_detail "mac: $("$LOG_CMD" show --last 15s --info --debug --predicate 'subsystem == "com.mirroring.macos" AND category == "TestState"' 2>/dev/null | grep TESTSTATE | tail -1 | sed 's/.*TESTSTATE/TESTSTATE/')"
        add_fail_detail "phone: $("$ADB" logcat -d 2>/dev/null | grep -E 'ShareSession|AndroidRuntime' | tail -5 | tr '\n' ' ')"
      fi
    fi
  done <<< "$out"
  if [ "$rc" -ne 0 ] && ! printf '%s' "$out" | grep -qE ' (FAIL|NOT BUILT|NOT RUN) '; then
    add_result "matrix_${grp}_exit" FAIL "matrix.sh exit=$rc"
  fi
}

if [ "${ADB_BLOCKED:-0}" -eq 0 ]; then
  "$ADB" exec-out screencap -p > "$SHOTS/phone-start.png" 2>/dev/null || true

  if [ "$QUICK" -eq 1 ]; then
    RUN_ROUNDS release
    RUN_ROUNDS wifi 3
    RUN_ROUNDS quality
    RUN_ROUNDS preflight
  elif [ "$FULL" -eq 1 ]; then
    RUN_ROUNDS release
    RUN_ROUNDS wifi 3
    WIFI_OK=0
    for _r in "${RESULTS[@]}"; do
      case "$_r" in wifi_recovery\|PASS\|*) WIFI_OK=1 ;; esac
    done
    if [ "$WIFI_OK" -eq 1 ]; then
      RUN_ROUNDS wifi 10
    else
      add_result "wifi_recovery_10" "NOT RUN" "skipped: wifi 3 did not pass"
    fi
    RUN_ROUNDS usb
    RUN_ROUNDS both
    RUN_ROUNDS quality
    RUN_ROUNDS preflight
    RUN_ROUNDS kill
    RUN_ROUNDS soak 10

    # Android unit tests ran inside build.sh all; read the JUnit XML.
    UNIT_SUMMARY="$(python3 - "$ROOT" <<'PY'
import glob, sys, xml.etree.ElementTree as ET
root = sys.argv[1]
files = glob.glob(root + "/apps/android/app/build/test-results/testReleaseUnitTest/*.xml")
t=f=e=0
for p in files:
    r = ET.parse(p).getroot()
    t += int(r.attrib.get("tests", 0)); f += int(r.attrib.get("failures", 0)); e += int(r.attrib.get("errors", 0))
print(f"tests={t} failures={f} errors={e} files={len(files)}")
PY
)"
    if printf '%s' "$UNIT_SUMMARY" | grep -q 'failures=0 errors=0' && ! printf '%s' "$UNIT_SUMMARY" | grep -q 'tests=0 '; then
      add_result "android_unit_test" PASS "$UNIT_SUMMARY"
    else
      add_result "android_unit_test" FAIL "$UNIT_SUMMARY"
      add_fail_detail "Android unit tests: $UNIT_SUMMARY"
    fi

    # macOS unit tests.
    xcodebuild -project apps/macos/Mirroring.xcodeproj -scheme Mirroring -configuration Debug \
      -derivedDataPath "$WORK/mac-dd" -destination 'platform=macOS,arch=arm64' \
      CODE_SIGNING_ALLOWED=NO test > "$WORK/mac-tests.log" 2>&1
    MRC=$?
    MSUM="$(grep -E 'Executed [0-9]+ tests' "$WORK/mac-tests.log" | tail -1 | sed 's/^[[:space:]]*//')"
    if [ "$MRC" -eq 0 ]; then
      add_result "mac_unit_test" PASS "${MSUM:-TEST SUCCEEDED}"
    else
      add_result "mac_unit_test" FAIL "rc=$MRC ${MSUM:-no summary}"
      add_fail_detail "macOS unit tests failed (rc=$MRC):"$'\n'"$(grep -E 'error:|failed|Executed' "$WORK/mac-tests.log" | tail -15)"
    fi
  else
    case "$GROUP" in
      wifi|soak) RUN_ROUNDS "$GROUP" 3 ;;
      *) RUN_ROUNDS "$GROUP" ;;
    esac
  fi

  # End screenshots after a clean stop.
  stop_sharing_ui
  sleep 2
  "$ADB" exec-out screencap -p > "$SHOTS/phone-end.png" 2>/dev/null || true
  if [ "$MAC_SHOT_OK" -eq 1 ]; then
    screencapture -x "$SHOTS/mac-end.png" >/dev/null 2>&1 || true
  fi
fi

if [ -f "$SHOTS/mac-start.png" ] && [ "$MAC_SHOT_OK" -eq 1 ]; then
  add_result "screenshots_mac" PASS "docs/shots/mac-start.png, mac-end.png"
else
  add_result "screenshots_mac" "NOT RUN" "screencapture failed (Screen Recording permission missing)"
fi
if [ -f "$SHOTS/phone-start.png" ]; then
  add_result "screenshots_phone" PASS "docs/shots/phone-start.png, phone-during-sharing.png (if sharing ran), phone-end.png"
else
  add_result "screenshots_phone" "NOT RUN" "adb screencap produced no files"
fi

# ---- write report ----
GIT_HASH="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
PHONE_MODEL="$("$ADB" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
ANDROID_VER="$("$ADB" shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')"
MACOS_VER="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
APK_TIME="$(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' dist/Mirroring.apk 2>/dev/null || echo missing)"
APP_TIME="$(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' dist/Mirroring.app/Contents/MacOS/Mirroring 2>/dev/null || echo missing)"
PASS_C=0; FAIL_C=0; NB_C=0; NR_C=0
for _r in "${RESULTS[@]}"; do
  IFS='|' read -r _a _b _c <<<"$_r"
  case "$_b" in
    PASS) PASS_C=$((PASS_C+1)) ;;
    FAIL) FAIL_C=$((FAIL_C+1)) ;;
    "NOT BUILT") NB_C=$((NB_C+1)) ;;
    "NOT RUN") NR_C=$((NR_C+1)) ;;
  esac
done

mkdir -p docs
{
  echo "# Autotest report ($(date '+%Y-%m-%d %H:%M'))"
  echo
  echo "Mode: \`$MODE_LABEL\`"
  echo
  echo "## 1. Environment"
  echo
  echo "- git hash: \`$GIT_HASH\`"
  echo "- APK build time: $APK_TIME (build duration: release ${BUILD_SECS:-?}s, debug ${DBG_SECS:-?}s)"
  echo "- Mac app build time: $APP_TIME"
  echo "- Phone: $PHONE_MODEL, Android $ANDROID_VER (adb serial $("$ADB" devices 2>/dev/null | awk 'NR==2{print $1}'))"
  echo "- macOS: $MACOS_VER"
  echo
  echo "## 2. Results"
  echo
  echo "| test | result | evidence |"
  echo "|---|---|---|"
  for _r in "${RESULTS[@]}"; do
    IFS='|' read -r _a _b _c <<<"$_r"
    _c="${_c//|/ /}"
    echo "| $_a | $_b | $_c |"
  done
  echo
  echo "Summary: $PASS_C PASS, $FAIL_C FAIL, $NB_C NOT BUILT, $NR_C NOT RUN"
  echo
  echo "## 3. FAIL details"
  echo
  if [ "$FAIL_C" -eq 0 ]; then
    echo "None."
  else
    for _d in "${FAIL_DETAILS[@]}"; do
      echo '```'
      echo "$_d"
      echo '```'
      echo
    done
  fi
  echo "## 4. Not automated"
  echo
  echo "- Mac screenshots: screencapture requires Screen Recording permission; marked NOT RUN if it failed."
  echo "- Phone PIN/pattern unlock: needs a person; the script stops if the lockscreen is showing."
  echo "- QR pairing: needs a person to scan; the script stops if the phone is not paired."
  echo "- Preflight cable-out / USB-debugging-off messages: USB media/preflight not built."
  echo "- Visual verification of the Mac connection-lost overlay and video picture quality."
  echo
  echo "## 5. Notes"
  echo
  echo "- Matrix test logs are in the run's temp directory; this report keeps the per-test evidence lines."
  echo "- Additions under tools/ and docs/ only; app code and build.sh were not changed."
} > "$OUT_DOC"

echo
echo "Report written to $OUT_DOC ($PASS_C PASS, $FAIL_C FAIL, $NB_C NOT BUILT, $NR_C NOT RUN)"
[ "$FAIL_C" -eq 0 ]
