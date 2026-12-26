# Mirroring Live Test Results

Last updated: 2026-12-23

**Note:** These results predate Phase S1. Wi-Fi media is now mutual-TLS TCP with protocol v3 and a per-session single-use media token. UDP/WebRTC/USB-media results below are void until re-run against the TCP/TLS media path.

## Build & unit test results

| Test | Result | Notes |
|------|--------|-------|
| `./build.sh all` | PASS | Android release APK, macOS app and DMG built into `dist/` |
| Android `testReleaseUnitTest` | PASS | 48 tests, 0 failures |
| macOS `xcodebuild test` | PASS | 42 tests, 0 failures, 1 skipped (`LivePairingTest` is opt-in) |

Environment: macOS 26.4.1 (arm64), phone `0008634A8000305` on Wi-Fi `192.168.1.3` (`TOMNET`), Mac on `192.168.1.2`, USB `adb` attached. `./build.sh` was run with JDK 17 and the signing variables from `~/.mirroring-signing`.

## Transport behavior (important)

The phone chooses the signaling transport at share start:

- If `adb reverse tcp:18080 tcp:18080` is active, signaling uses `127.0.0.1:18080` (USB tunnel).
- Otherwise it uses the Bonjour-discovered Mac address, e.g. `192.168.1.2:18080` (Wi-Fi).

WebRTC media is **not** carried over the USB tunnel. There is no STUN/TURN; media uses LAN host candidates and therefore requires the phone and Mac to reach each other on Wi-Fi. Turning off the phone's Wi-Fi while USB is attached still lets signaling reach the Mac (offer/answer), but ICE cannot establish a media path, so the Mac mirror window stays black. USB-only media is not implemented.

When both links were active in previous tests, signaling ran over USB and video ran over Wi-Fi. Wi-Fi-only (with `adb reverse --remove-all`) was also verified: `TLS connecting to 192.168.1.2:18080`, Mac received the offer, ICE connected, and video arrived (`video size 862x1920`).

## Live device tests

| # | Test | Result | Evidence |
|---|------|--------|----------|
| L1 | Live pairing with manual 9-digit check code | PASS | Mac generated `976-875-091`; adb-driven Android keypad entry completed; Mac logged `paired devices=1` and `LIVE_PAIRING_SUCCESS`; Android Home shows `SATHISH` / `Mac` / `Paired` |
| L2 | Entire-screen consent | PASS | System consent defaults to `Share entire screen`; tapping `Share screen` grants whole-display capture |
| L3 | Portrait sharing and Mac aspect fit | PASS | Android capture `862x1920 @ 30fps`; Mac logs `video size 862x1920` and window fit `aspect 0.449 content=346x771` |
| L4 | Rotation portrait → landscape → portrait | PASS | Android `Display rotated: capture resized to 1920x862`; Mac logged `video size 1920x862` and refit landscape; rotating back restored portrait capture and window |
| L5 | Wi-Fi-only signaling and media (`adb reverse` removed) | PASS | `TLS connecting to 192.168.1.2:18080`; Mac handled offer, ICE state `connected`, `video size 862x1920` |
| L6 | USB signaling + Wi-Fi media | PASS | `TLS connecting to 127.0.0.1:18080`; Mac handled offer, ICE state `connected`, `video size 862x1920` |
| L7 | USB-only (phone Wi-Fi disabled) | NOT SUPPORTED | Signaling reached Mac (`127.0.0.1:18080`, offer handled) but media never connected; mirror window black. Expected with current LAN-only media design |
| L8 | Stop from phone and reconnect without closing Mac mirror window | PASS | Notification Stop ended session; new share sent a fresh offer; Mac created a new receiver/renderer and received `video size 862x1920` again |
| L9 | Persistent notification and Stop action | PASS | Notification shows `Sharing your screen` / `Tap to stop sharing` with `Stop`; action stops the session |
| L10 | Android notification permission and content intent | PASS | `POST_NOTIFICATIONS` requested once; granting works; tapping notification opens the app |
| L11 | Android debug overlay | PASS | Live scrolling showed ~22–29 FPS and 1–1.8 Mbps (later sample up to 4.59 Mbps in the Mac sync test); static screens can legitimately report near 0 FPS/bitrate; RTT is 0–37 ms on LAN, not a WAN measurement |
| L12 | Mac debug stats overlay | PASS | Previously all zeros because `MirroringSessionReceiver` stats were stubbed. Implemented `RTCStatisticsReport` collection (1 Hz): live logs during Settings scrolling showed `fps=28–29`, `mbps=1.67–4.59`, `rtt=8–37`; values are wired to `sessionHandler.debugStats` used by the green Stats overlay |
| L13 | Mac launch and relaunch stability | PASS | Fixed an AppKit crash on relaunch (`EXC_BREAKPOINT` in `-[NSWindow restoreStateWithCoder:]`): app now removes its stale temporary `.savedState` at launch and marks windows non-restorable. Relaunch verified with listener ready and no new crash report |
| L14 | Connection loss and phone Reconnect (Wi-Fi off → on) | PASS | `adb shell svc wifi disable` during sharing: Android logged `ICE connection state: DISCONNECTED — stopping share`; after ~3 s the phone UI showed `Connection lost`, `The connection to your Mac was lost.`, `Tap Reconnect to start sharing again.`, and `Reconnect` (no stale `Stop sharing`). Mac logged ICE state `5` and `isReceiving changed to 0`. After Wi-Fi re-enabled, tapping `Reconnect` opened consent; new session `73df7cbd…` created a new Mac receiver, logged `attaching existing video track to new renderer`, `video size 862x1920`, and stats `fps=5 mbps=0.16 rtt=10` with no black window |
| L15 | Rapid Stop sharing → Start sharing | PASS | Stopping from the phone and immediately starting again logged `MediaProjection stopped by system`, then a fresh session `6a9bfd28…`; Mac logged `attaching video track to renderer`, `video size 862x1920`, and stats `fps=3 mbps=0.22`; the stale old-session `onStopped` callback did not stop the new session |
| L16 | Mac connection-lost state | PASS (logs + code; visual capture unavailable) | Mac transitions to `isReceiving = 0` on ICE loss; the dead no-op `Reconnect` button was removed and the overlay now tells the user to start sharing again from the phone. Phone-side Reconnect verified live in L14 |

## Not run / remaining manual tests

| # | Test | Status |
|---|------|--------|
| N1 | 10-minute continuous sharing stability | NOT RUN |
| N2 | Lock / unlock phone while sharing | NOT RUN |
| N3 | Automatic recovery without tapping Reconnect after Wi-Fi loss | NOT IMPLEMENTED — manual Reconnect verified (L14) |
| N4 | Force-stop phone app and verify Mac connection-lost UI | NOT RUN |
| N5 | Quit Mac app while phone is sharing | NOT RUN |
| N6 | Mac mirror window Stop button | NOT RUN (wired to `sessionHandler.stop()`) |
| N7 | Mac connection-lost overlay visual appearance | NOT CAPTURED — screen capture unavailable; behavior verified by logs/code and phone Reconnect (L14) |
| N8 | QR-code camera pairing live | NOT RUN (manual check-code pairing verified live; QR parsing/pinning covered by unit tests) |
| N9 | Unpair / Forget from both apps end-to-end | NOT RUN |
| N10 | Wrong certificate / pin mismatch refusal end-to-end | NOT RUN |
| N11 | Network loss during pairing | NOT RUN |

## Live device tests — Crash fix pass (2026-12-23)

Tested after rewriting `ShareSession.kt` with single-thread executor, generation numbers, and deferred close/dispose. Phone `0008634A8000305`, Android 16, Wi-Fi `192.168.1.3` (`TOMNET`), USB `adb` attached.

| # | Test | Result | Evidence |
|---|------|--------|----------|
| L17 | App install and launch | PASS | `adb install -r dist/Mirroring.apk` succeeded; app launched to Home screen with SATHISH Mac paired |
| L18 | Start sharing with MediaProjection consent | PASS | Tapped "Start sharing", granted system consent dialog; phone UI shows "Sharing your screen with SATHISH" |
| L19 | Wifi toggle ×10 rounds (disable 8s, enable 25s) | PASS (no crashes) | 0 `backtrace:` lines in `adb logcat -b crash -d` after each round. Phone stayed in "Sharing" state throughout. FPS: 0 during/after toggles (media path does not auto-recover after reconnect — see Known issues) |
| L20 | Stop from phone → start again | PASS | Tapped "Stop sharing": phone UI shows "Not sharing". Tapped "Start sharing": granted consent; FPS: 2 on fresh start |
| L21 | Stop from Mac → start again | NOT RUN | Cannot control macOS UI without Apple Events authorization (not granted) |
| L22 | Mac state reaches "receiving" with frames | NOT RUN | `/usr/bin/log show` does not emit `subsystem == "com.mirroring.macos"` entries; Mac state could not be verified via unified log |

Crash log was cleared with `adb logcat -b crash -c` before testing. Final crash backtrace count: 0.

### Files changed in this pass

- `apps/android/app/src/main/java/com/mirroring/android/screen/session/ShareSession.kt` — rewritten: single-thread executor for all session operations, generation numbers on PeerConnection (stale callbacks ignored), PeerConnectionFactory/video source/video track kept alive across reconnects (only PeerConnection closed+disposed on reconnect), close+dispose both on executor, stats poll on executor with state check, executor shutdown only on final teardown, thread-name logging at create/close/dispose
- `apps/macos/Mirroring/MirroringApp.swift` — added 10 s connecting timeout (→ .lost), closed/failed PeerConnection → .lost immediately, `receiverState` replaces `isReceiving`
- `apps/macos/Mirroring/Network/MirroringSessionReceiver.swift` — `onConnectionLost` called on PC `.closed`/`.failed`/`.disconnected`
- `apps/macos/Mirroring/Views/MirroringWindowView.swift` — UI driven by `receiverState` (`connecting`/`receiving`/`lost`), "Frames: X fps" in debug overlay
- `apps/macos/Mirroring/Models/UiStates.swift` — `MirroringWindowUiState`: `connecting`/`receiving`/`lost`; `DebugStats` gains `framesPerSecond`

## Known issues & limitations

1. **Audio not supported** — view-only mirroring per `AGENTS.md`.
2. **Wi-Fi required for video** — `adb reverse` carries signaling only; USB-only streaming is not supported.
3. **Media path does not auto-recover after Wi-Fi loss** — after `adb shell svc wifi disable` → enable, ICE disconnects and reconnects (new PeerConnection generated), but FPS stays at 0 and no frames flow. Root cause under investigation. Fresh stop→start works (frames flow).
4. **Reconnect is automatic (max 3, every 2 s)** on the phone; Mac auto-reconnect not yet implemented.
5. **After notification Stop** — the launcher was observed as the top resumed activity; cause not investigated.
6. **Static-screen stats** — FPS/bitrate can legitimately read low or zero when nothing changes.
7. **Mac unified log** — `subsystem == "com.mirroring.macos"` entries do not appear in `log show` output; Mac state could not be verified via unified log during this pass.
