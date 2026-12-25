# Mirroring — test results (2026-12-23)

Current status: These results predate Phase S1. Wi-Fi media is now mutual-TLS TCP with protocol v3 and a per-session single-use media token (`AGENTS.md`). Pairing/capture results below may still apply, but UDP/WebRTC/USB-media results are void until re-run against the TCP/TLS media path. Full details and evidence are in [`live-test.md`](live-test.md).

## Environment

- macOS 26.4.1 (arm64), Xcode 26.5 SDK, Mac Wi-Fi IP `192.168.1.2`.
- Phone `0008634A8000305` (Nothing phone), Android 16, Wi-Fi `192.168.1.3` on `TOMNET`; USB `adb` attached.
- Build: `JAVA_HOME=/Library/Java/JavaVirtualMachines/jdk-17.jdk/Contents/Home ./build.sh all` (sets signing values from `~/.mirroring-signing`).
- Outputs: `dist/Mirroring.apk`, `dist/Mirroring.app`, `dist/Mirroring.dmg`.

## Automated tests

| Suite | Command | Result |
|-------|---------|--------|
| Android release unit tests | `./gradlew testReleaseUnitTest` (run by `./build.sh all`) | **PASS** — 48 tests, 0 failures |
| macOS unit tests | `xcodebuild -project apps/macos/Mirroring.xcodeproj -scheme Mirroring -configuration Debug -derivedDataPath /tmp/mirroring-dd -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO test` | **PASS** — 42 tests, 0 failures, 1 skipped |
| Full build | `./build.sh all` | **PASS** |

Android test breakdown: `PairingStore` 9, `ProtocolParser` 18, `CheckCode` 7, `PairingTargetResolver` 6, `ShareServiceConsent` 4, `UsbTunnelManager` 4.

macOS test files: `CertificateFingerprintTest`, `PairingStoreTest`, `SignalingParserTest`, `TLSServerLoopbackTest`, `CheckCodeTest`, `USBDeviceManagerTest`, `PairingIntegrationTest`, and `LivePairingTest`. `LivePairingTest` is skipped unless `/tmp/mirroring-live-pairing.enabled` exists. The test host disables its signaling server when `XCTestConfigurationFilePath` is set.

## Live device results (summary)

| Area | Result | Notes |
|------|--------|-------|
| Manual check-code pairing | PASS | Mac code `976-875-091`; adb keypad entry; paired device persisted; Home shows `SATHISH` + `Paired` |
| Entire-screen capture | PASS | Consent defaults to `Share entire screen`; `Share screen` captures the whole display (API 34+ `MediaProjectionConfig.createConfigForDefaultDisplay()`) |
| Portrait video | PASS | Capture `862x1920 @ 30fps`; Mac `video size 862x1920`; window fit `aspect 0.449 content=346x771` |
| Rotation | PASS | Capture resizes to `1920x862` in landscape and back; Mac window refits using actual video aspect |
| Reconnect without closing Mac window | PASS | New `session_offer` stops the old receiver synchronously (`stopAndWait`) and increments `sessionGeneration` so a fresh renderer view is created; video resumes, no black window |
| Connection loss + phone Reconnect | PASS | Wi-Fi disabled mid-share: Android logged `ICE connection state: DISCONNECTED — stopping share`; within ~3 s phone UI showed `Connection lost` + `Reconnect` (no stale `Stop sharing`); Mac logged ICE state 5 / `isReceiving changed to 0`. Wi-Fi re-enabled and Reconnect tapped: new session, Mac `video size 862x1920`, stats `fps=5 mbps=0.16 rtt=10`, no black window |
| Rapid Stop sharing → Start sharing | PASS | Stop followed immediately by Start created a fresh session; Mac `attaching video track to renderer`, `video size 862x1920`, stats `fps=3 mbps=0.22`; stale old-session `onStopped` no longer stops the new session |
| Mac connection-lost UI | PASS (logs + code; visual capture unavailable) | Mac drops to `isReceiving = 0` on ICE loss; dead no-op Reconnect button removed; overlay tells user to start sharing again from the phone |
| Notification | PASS | `POST_NOTIFICATIONS` requested; persistent sharing notification with working Stop action and content intent |
| Transport | PASS for Wi-Fi and dual-link | USB `adb reverse` carries signaling (`127.0.0.1:18080`); media requires Wi-Fi (LAN host candidates). Removing reverse gives pure Wi-Fi signaling to `192.168.1.2:18080` and works. Turning Wi-Fi off gives a black mirror window (no media path); USB-only media is not supported |
| Android debug stats | PASS | Live scrolls showed ~22–29 FPS, ~1–1.8 Mbps (up to 4.59 Mbps in Mac sync run), RTT 0–37 ms on LAN |
| Mac debug stats | PASS | Implemented `RTCStatisticsReport` collection at 1 Hz: live logs during scrolling showed FPS 28–29, bitrate 1.67–4.59 Mbps, RTT 8–37 ms; wired to the green Stats overlay |
| Mac relaunch | PASS | Fixed AppKit state-restoration crash (`EXC_BREAKPOINT` in `-[NSWindow restoreStateWithCoder:]`) by deleting stale temporary `.savedState` and marking windows non-restorable |

## Defects fixed in this pass

- **Mac stats overlay was all zeros**: `MirroringSessionReceiver.startStats`/`collectStats` were stubs. Now collects `inbound-rtp` `bytesReceived`/`framesDecoded` deltas for FPS and bitrate and selected `candidate-pair.currentRoundTripTime` for RTT.
- **App relaunch crash**: AppKit restored yesterday's window state and crashed in `NSWindow restoreStateWithCoder`. AppDelegate now removes `NSTemporaryDirectory()/<bundle-id>.savedState` at startup and sets `isRestorable = false` on windows.
- **Connection-lost UI stuck on “Stop sharing”**: `MirroringScreen` evaluated `connectionLost = System.currentTimeMillis() - lastStatsTime > 3000` only during composition, with no ticking Compose state, so stopping stats never triggered recomposition. Added a 500 ms ticker and gated `connectionLost` on `isSharing`; after Wi-Fi loss the phone now shows `Connection lost` and `Reconnect`.
- **Reconnect black screen**: on each `session_offer` the handler now stops the previous receiver synchronously (`stopAndWait`) and increments `sessionGeneration`, keyed onto `VideoRendererView` so a stale renderer/track cannot survive into the next session. Verified by network-loss Reconnect and rapid stop/restart with non-zero Mac stats and no black window.
- **Rapid restart race**: a previous session's `onStopped` callback could call `stopSelf()` after a new session had started; `ShareService` now tracks a session generation and ignores stale stop callbacks.
- **Mac connection-lost overlay**: removed the dead no-op `Reconnect` button; overlay now instructs the user to start sharing again from the phone (phone Reconnect verified live).
- **Window fit/rotation**: video-size observer drives `videoAspectRatio`; AspectView fits and recenters the Mac window to the actual video aspect.
- **Whole-screen capture**: Android uses `MediaProjectionConfig.createConfigForDefaultDisplay()` on API 34+ instead of the single-app chooser.
- **Stats correctness**: Android FPS uses frame deltas; bitrate uses bytes delta × 8 / seconds.
- **Notification permission**: `POST_NOTIFICATIONS` added and requested at share start; notification has Stop action and opens the app.
- **Invalid SF Symbols** in Mac Home replaced with valid names.

## Not run

10-minute continuous share; lock/unlock; automatic recovery without tapping Reconnect after Wi-Fi loss (not implemented); force-stop phone app; quit Mac app; Mac Stop button; visual capture of the Mac connection-lost overlay; QR camera pairing live; unpair/forget end-to-end; wrong-cert refusal end-to-end; network loss during pairing. See [`live-test.md`](live-test.md) for the full checklist.

## Phase 1 bug-fix pass (2026-12-23)

Fixed: Android crash during sharing (`ShareSession.tearDown` no longer blocks on the worker thread and invokes the stop callback on the main thread), frozen frame on Mac (video track cleared from renderer on stop/connection-lost), and small blurry Mac mirroring window (now 900x600 default, freely resizable). Connection-lost state is wired on both Android (stats-stale Reconnect) and Mac (ICE-loss overlay). No new live tests were run in this pass; all manual tests above remain **NOT RUN**.

Automated tests: Android `testReleaseUnitTest` PASS (48 tests, 0 failures); macOS `xcodebuild test` PASS (42 tests, 0 failures, 1 skipped); `./build.sh all` PASS.

## Phase 1 state-machine pass (2026-12-23)

Fixed: black mirroring window with "LIVE: receiving" status after Wi-Fi loss or reconnect.

- **Mac**: replaced `isReceiving` boolean with `receiverState` (`idle` → `connecting` → `receiving` → `lost`). "receiving" is only entered after the first decoded frame (`onFrameReceived`). No frames for 3 s → `lost` (stale-frame monitor, independent of ICE timers). On `session_offer`, ICE loss, or stop: full teardown of receiver, PeerConnection, track, renderer; `videoView` cleared; new renderer bound from `VideoRendererView.makeNSView` (not a stored property). Debug overlay adds "Frames: X fps". Auto-reconnect on Mac: max 3 attempts, every 2 s.
- **Android**: on ICE disconnect/failed/closed, close the PeerConnection and send `session_stopped(connection_lost)`; keep MediaProjection + capture + foreground service running. Automatic reconnect retry: max 3, every 2 s, builds a new PeerConnection and offer, reusing the existing capturer/video source/video track. Stop from either side clears everything on both sides.
- `DebugStats` gains `framesPerSecond` on both platforms.

No new live tests were run in this pass; all manual tests above remain **NOT RUN**.

Automated tests: Android `testReleaseUnitTest` PASS (48 tests, 0 failures); macOS `xcodebuild test` PASS (42 tests, 0 failures, 1 skipped); `./build.sh all` PASS.

## Known limitations

- View-only: no audio, touch, clipboard, or file transfer.
- WebRTC media requires Wi-Fi LAN connectivity; `adb reverse` is signaling-only and USB-only streaming is not implemented.
- Reconnect is manual and phone-initiated; there is no automatic reconnect from the Mac.
- After notification Stop, the launcher was seen as the top resumed activity; not investigated.
- Static-content FPS/bitrate can legitimately read low/zero; RTT is LAN round-trip time from the selected candidate pair, not a WAN latency measurement.
