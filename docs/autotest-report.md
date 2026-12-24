# Autotest report (2026-12-24)

## 1. Environment

- git hash: `54cc563` (working tree had pre-existing uncommitted app changes; this test job did not change app code or `build.sh`)
- APK build time: `2026-12-24 17:19:10` (`./build.sh all` took 88 s; `tools/build-debug.sh` took 12 s)
- Mac app build time: `2026-12-24 17:20:17` (`dist/Mirroring.app/Contents/MacOS/Mirroring`, Release)
- Phone: `A142P`, Android `17`, adb serial `0008634A8000305`, Wi-Fi `192.168.1.3`
- macOS: `26.4.1` (Mac Wi-Fi `192.168.1.2`)
- Note: `JAVA_HOME` in the shell pointed at a missing `jdk-17.0.1.jdk`; builds were run with `JAVA_HOME=/Library/Java/JavaVirtualMachines/jdk-17.jdk/Contents/Home`.

## 2. Results

| test | result | evidence |
|---|---|---|
| env_adb_device | PASS | `adb devices`: `0008634A8000305	device` |
| env_phone_unlocked | PASS | `mWakefulness=Awake`, `mStayOn=true`, focus `com.mirroring.android/.MainActivity` |
| env_mac_screenshots | NOT RUN | `screencapture -x`: `could not create image from display` (Screen Recording permission missing) |
| env_debug_receiver | PASS | `set_mode wifi`: `Broadcast completed: result=1` |
| env_mac_teststate | PASS | `TESTSTATE state=idle mode=none fps=0 size=0x0 session=none` every 1 s |
| env_phone_paired | PASS | `shared_prefs/mirroring_pairing.xml`: `paired_devices` has `SATHISH` |
| build_release | PASS | `./build.sh all` rc=0, `dist/Mirroring.apk` 68M |
| build_debug | PASS | `./tools/build-debug.sh` rc=0, `dist/Mirroring-debug.apk` 76M |
| install_apks | PASS | `adb install -r` release then debug: `Success`, `DEBUGGABLE` set, pairing kept |
| release_clean | PASS | `unzip -p dist/Mirroring.apk 'classes*.dex' \| grep -c TestControlReceiver` = 0 |
| wifi_only_stream | FAIL | `mode=wifi addr=none` (frames did flow: TESTSTATE `state=receiving mode=wifi`; `addr=none` because `TLS connecting to` was absent from logcat) |
| wifi_recovery | FAIL | `0/3, phone crashes=0, mac crashes=0`; Mac stayed `state=lost mode=wifi fps=0 size=0x0` |
| wifi_recovery_10 | NOT RUN | skipped: wifi 3 failed (per AUTOTEST.md) |
| usb_only_stream | NOT BUILT | `USB media path not implemented` (`set_mode usb` result=0) |
| both_prefers_usb | NOT BUILT | `USB media path not implemented` |
| wifi_only_ignores_usb | NOT BUILT | `needs mode control` (matrix returns before mode test when USB not built) |
| quality | NOT BUILT | `no quality control` (`set_quality` result=0) |
| preflight | NOT BUILT | `no query control` (`query` result=0; no TESTSTATE log) |
| kill_phone_app | PASS | `mac state=lost, no mac crash` |
| kill_mac_app | FAIL | matrix: `alive=18985 sharing= phone crashes=0`; manual: alive at 10 s, then native SIGSEGV at 17:28:37 |
| mac_after_phone_stop | FAIL | 15 s after phone showed `Not sharing` (17:11:33): `TESTSTATE state=lost mode=wifi fps=3 size=970x2160 session=f76892ab` |
| soak | PASS | `./matrix.sh soak 3`: `PASS 3 min` (6/6 samples receiving fps>0, phone/mac crashes=0 at that time) |
| android_unit_test | PASS | `suites=6 tests=48 failures=0 errors=0` (JUnit XML, run by `build.sh all`) |
| mac_unit_test | PASS | `Executed 43 tests, with 1 test skipped and 0 failures (0 unexpected)`, `** TEST SUCCEEDED **` |
| screenshots_phone | PASS | `docs/shots/phone-start.png`, `phone-during-sharing.png`, `phone-stopped.png`, `phone-end.png` via `adb exec-out screencap -p` |
| screenshots_mac | NOT RUN | `screencapture -x` failed (permission) |
| tools_autotest_syntax | PASS | `bash -n tools/autotest.sh` OK; `bash -n matrix.sh` OK |
| tools_autotest_quick_twice | NOT RUN | two-run validation skipped at user's request; one earlier quick run completed (pre-quote-fix: 9 PASS/2 FAIL), a later run was aborted during wifi (matrix exit=143) |

Summary: 16 PASS, 4 FAIL, 4 NOT BUILT, 4 NOT RUN.

## 3. FAIL details

### wifi_only_stream

Matrix output:
```
wifi_only_stream             FAIL      mode=wifi addr=none
```
Mac TESTSTATE (same flow, soak/manual run) shows media actually flowing:
```
TESTSTATE state=receiving mode=wifi fps=16 size=970x2160 session=f76892ab
```
`last_addr()` in `matrix.sh` greps `adb logcat -d` for `TLS connecting to`, which was not present (no such line in logcat), so `addr=none` even though `mode=wifi` and fps>0.
Guess: `Log.d(TAG, "TLS connecting to ...")` in `ShareSession.connectTls` is missing from the captured logcat buffer/level; the test cannot verify the Wi-Fi (non-loopback) address. Not an app streaming failure.

### wifi_recovery

Matrix output:
```
wifi_recovery                FAIL      0/3, phone crashes=0, mac crashes=0
```
Phone logcat:
```
12-24 17:02:22.501 15719 15754 E ShareSession: Caused by: android.system.ErrnoException: connect failed: ENETUNREACH (Network is unreachable)
12-24 17:02:52.503 15719 15928 I ShareSession: Reconnect budget (2 min) exhausted — waiting for manual Reconnect
```
Mac TESTSTATE afterwards:
```
TESTSTATE state=lost mode=wifi fps=0 size=0x0 session=9a4a2f1b
```
Guess: after Wi-Fi off/on the phone's reconnect attempts hit `ENETUNREACH` and the 2-minute reconnect budget expired without a new session; frames did not return automatically (Phase 0 gate a not met). No crash.

### kill_mac_app

Matrix output:
```
kill_mac_app                 FAIL      alive=18985 sharing= phone crashes=0
```
`sharing=` is empty because the debug `query` command is not implemented (result=0, no `MirroringTest` TESTSTATE log), so `getf "$q" sharing` returns nothing.

Manual re-test via adb shell (start sharing until Mac `state=receiving mode=wifi fps=4 size=970x2160`, then `pkill -x Mirroring`):
```
10 s after kill: pid 27397 alive, crash buffer empty, UI: "Connection lost" / "Reconnect", ShareService foreground
```
Then ~29 s after kill, during reconnect attempts:
```
12-24 17:28:37.159 27397 27687 F libc    : Fatal signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x4ea664a00 in tid 27687 (ShareCapture), pid 27397 (rroring.android)
12-24 17:28:37.896 28232 28232 F DEBUG   : backtrace:
12-24 17:28:37.896 28232 28232 F DEBUG   : #06 ... org.webrtc.NativeAndroidVideoTrackSource.setState+0
12-24 17:28:37.896 28232 28232 F DEBUG   : #10 ... org.webrtc.VideoSource$1.onCapturerStopped+0
12-24 17:28:37.896 28232 28232 F DEBUG   : #14 ... org.webrtc.ScreenCapturerAndroid$1.run+0
```
Guess: a native WebRTC object (video track source / capturer callback) is used after disposal/teardown while the phone is reconnecting after the Mac disappears. Also the 10 s wait in `matrix.sh` is too short to catch this crash.

### mac_after_phone_stop

Phone showed `Not sharing` at 17:11:33 after tapping `Stop sharing`; 15 s later:
```
TESTSTATE state=lost mode=wifi fps=3 size=970x2160 session=f76892ab
```
Guess: on `session_stopped`/stop the Mac receiver does not reset `receiverState`/fps to idle (stale `lost` + fps/size), until the app is relaunched.

## 4. Not automated

- Mac screenshots: `screencapture` needs Screen Recording permission for Terminal (failed with `could not create image from display`).
- Phone PIN/pattern unlock: needs a person if a lock screen appears.
- QR pairing: needs a person to scan the QR.
- USB-only, both-links, quality and preflight tests: features are NOT BUILT (`set_mode usb`, `set_quality`, `query` return 0).
- Preflight cable-out / USB-debugging-off messages.
- Visual verification of Mac connection-lost overlay and picture quality.
- Two identical `tools/autotest.sh --quick` runs were deferred at the user's request.

## 5. Notes

- `matrix.sh` `ask` steps were replaced with `tools/uitap.py` taps (`tap_text`, `start_share`, automated scrolling in `t_quality`) and an optional `AUTOTEST_SHOT_DIR` screenshot hook; `matrix.sh` is untracked in the repo root and was left uncommitted per the "commit tools/ and docs/ only" rule.
- `tools/autotest.sh` implements `--quick`, `--full`, `--group <name>`, writes this report, restores Wi-Fi on / reverse / screen timeout / stayon off / Mac app running in a trap, and exits non-zero on FAIL. Only written and syntax-checked here; its two-run stability check is NOT RUN.
- Phone left at: Wi-Fi on, `adb reverse tcp:18080 tcp:18080` restored, screen timeout 1800000, stayon off, app on Home, Mac app running.
