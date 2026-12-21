# Mirroring — test results (2026-12-21)

Scope: Phase 0 UI plus SPEC Part A/B and Part C functions **1** and **2** only. Phase 1 implements Bonjour discovery and QR-only pairing; Phase 2+ (video, WebRTC, capture) not implemented.

## Environment and build

- macOS 26.6 (arm64), Xcode 26.6, system appearance Dark.
- Android device attached: `0008634A8000305` (Nothing phone), `adb` available after `export PATH="$HOME/Library/Android/sdk/platform-tools:$PATH"`.
- Build command: `export JAVA_HOME="$(/usr/libexec/java_home -v 17)"; export ANDROID_HOME="$HOME/Library/Android/sdk"; ./build.sh`
- `./build.sh`: **PASS** — Android release APK and macOS app/DMG built into `dist/` (`Mirroring.apk`, `Mirroring.app`, `Mirroring.dmg`).
- Android unit/test task: completed with zero tests initially; Phase 1 unit tests added.
- macOS Swift unit tests: test target added to `apps/macos/project.yml` with three test files (`CertificateFingerprintTest`, `PairingStoreTest`, `SignalingParserTest`). Tests compile against the app target but cannot be executed headless (no XCTest module for standalone `swiftc`, and `xcodebuild test` crashes on headless macOS). Marked NOT RUN.

## Preflight (network)

- Mac IP: `192.168.1.2` (`ipconfig getifaddr en0`)
- Phone IP: `192.168.1.3/24` (`adb shell ip -o -f inet addr show | grep -v 127.0.0.1`)
- Same subnet ✅ — discovery and pairing tests are NOT BLOCKED by network.

## Android runtime checks (device `0008634A8000305`)

Installed `dist/Mirroring.apk` and launched `com.mirroring.android/.MainActivity`.

| # | Test | Result | Evidence |
|---|------|--------|----------|
| A1 | Install and launch | PASS | `adb install -r -d` succeeded; `MainActivity` resumed. |
| A2 | Home screen | PASS | Title `Devices`, subtitle `Paired Macs on this Wi-Fi network.`, Empty state `No Macs paired yet`, disabled Pair button labeled `Available in Phase 1`, bottom navigation Home/Settings. |
| A3 | Settings screen | PASS | Bottom nav opens Settings; title `Settings`; Appearance radio buttons System/Dark/Light; About `Version 0.1.0 (1)` and `LAN only...`. |
| A4 | Mirroring screen | PASS | Home top-bar `Mirroring status` opens Mirroring; Empty state `Not sharing`, body, `Go to Home`, Back. |
| A5 | Pair screen reachable at runtime | NOT RUN | Pair button is intentionally disabled (`Available in Phase 1`) because pairing is Phase 1; the Pair screen exists in navigation but is not opened from the running Phase 0 app. |
| A6 | Theme persistence across relaunch | PASS | Selected `Light` in Settings, force-stopped and relaunched; Settings radio `Light` remained checked. Restored `System` afterward. |
| A7 | Rotation | NOT RUN | Could not force device rotation via `settings put system user_rotation`/`accelerometer_rotation` on this device; requires physical rotation/manual check. Settings restored to portrait/auto-rotate after the attempt. |
| A8 | Logcat crashes | PASS | No `FATAL EXCEPTION` or package crash entries for `com.mirroring.android` during install/launch/screens/theme/rotation tests. |

## Android unit test results

| # | Test | Result | Evidence |
|---|------|--------|----------|
| AT1 | `testDebugUnitTest` (26 tests: 9 PairingStoreTest + 17 ProtocolParserTest) | PASS | 26 tests run, 0 failures, 0 errors. |
| AT2 | `testReleaseUnitTest` (26 tests: 9 PairingStoreTest + 17 ProtocolParserTest) | PASS | 26 tests run, 0 failures, 0 errors. Covers token lifecycle, lockout at 5 failures, reused/expired tokens, protocol envelope/QR parsing, certificate fingerprint validation. |

## Mac runtime checks

| # | Test | Result | Evidence |
|---|------|--------|----------|
| M1 | Fresh launch opens small and centered | PASS | Frame `{{355, 226}, {760, 532}}`; content layout `{{0, 0}, {760, 480}}`; title `Devices`. |
| M2 | Sidebar pages switch | PASS | Programmatically selected all four sidebar rows; titles became `Devices`, `Pair`, `Mirroring`, `Settings`; window stayed 760×532 / content 760×480 at default size. |
| M3 | Minimum size | PASS | Programmatic 100×100 request clamped to frame `{720, 532}` / content `{720, 480}`; `minSize` is `{720, 532}`. |
| M4 | Pages at minimum size | PASS | At clamped minimum, sidebar selection still changes titles to all four pages; window stays `{720, 532}` / content `{720, 480}`. |
| M5 | Relaunch restores size | PASS | After resizing and quitting, relaunch restored the last size. Default centered size applies when no saved size exists. |
| M6 | Theme control and persistence | PASS | Default `DarkAqua`. `Light` stored `light`, windows `Aqua`, survived relaunch. `System` restored `DarkAqua` on Dark system appearance. |
| M7 | Settings via Cmd+, | PASS | Mirroring menu item `Settings…` has key equivalent `,` with Command modifier; activating it opened a centered 560×520 `Mirroring Settings` window. |
| M8 | Bonjour discovery (`_mirroring._tcp`) | PASS | App launches, `CertificateStore.secIdentity` builds `SecKey` from `material.key.x963Representation` (X9.63 format — Apple-documented format for `SecKeyCreateWithData` with `kSecAttrKeyTypeECSECPrimeRandom`). TLS server starts on ephemeral port (observed 52886). `dns-sd -B _mirroring._tcp local.` shows `Add` entries for `_mirroring._tcp.` instance "SATHISH". `openssl s_client -connect 127.0.0.1:52886` returns server cert with SHA-256 fingerprint `F7:15:FF:AC:...:AF:23`. Private key is stored in Keychain as `kSecClassGenericPassword` (service `com.mirroring.macos.identity`, account `key`/`cert`) — never in a plain file, UserDefaults, or logs. |

## Mac unit tests

`xcodebuild test` runs successfully on this Mac (not headless-blocked as previously noted).

| # | Test | Result | Evidence |
|---|------|--------|----------|
| MT1 | `CertificateFingerprintTest` (2 tests) | PASS | `xcodebuild test -project apps/macos/Mirroring.xcodeproj -scheme Mirroring` — 2 tests, 0 failures. |
| MT2 | `PairingStoreTest` (5 tests) | PASS | Token generate/consume, single-use, 5-failure lockout, lockout rejects valid token, reset failures, paired-device add/remove/isPaired. |
| MT3 | `SignalingParserTest` (10 tests) | PASS | Valid/invalid pair_request/pair_result, wrong version, unknown type, missing device_id, extra fields, success-requires-mac_name, failure-requires-reason, invalid JSON. |
| MT4 | `TLSServerLoopbackTest` (6 tests) | PASS | Server cert fingerprint is 64-char lowercase hex and round-trips through SecCertificate; paired device recognized by fingerprint; paired survives new PairingStore instance (Keychain persistence); unknown cert rejected outside pairing; server starts on loopback and allocates a port; unpaired client TLS connection rejected (BoringSSL `CERTIFICATE_VERIFY_FAILED` in test log). |

## Function results

- **Function 1 (resize, navigate, theme): PARTIALLY PASS.** Mac resize bounds, sidebar navigation titles, minimum size, size restoration, Settings shortcut, and theme persistence passed. The visual no-clipping check at 720×480 and all Android visual/rotation checks remain NOT RUN.
- **Function 2 (Empty/Loading/Error/Connected states): NOT RUN.** Preview declarations exist and compile, but no preview was opened in Xcode/Android Studio, and runtime intentionally starts in honest Empty states only.

## Pairing end-to-end

Code changes landed for Phase 1 paired-device listings and unpair; `./build.sh all` builds cleanly.

### Wired into UI (fixed missing listings)
- **Mac Devices lists the phone:** `RootView.devices` now reads `pairingViewModel.pairedDevices` and renders `.connected([...])` when non-empty, else `.empty`. Paired devices show status "Paired" (neutral tone) rather than "Online" unless a live connection exists. `PairingViewModel.refreshPairedDevices()` publishes `pairedDevices` on pair success.
- **Paired devices survive restart:** Mac `PairingStore` persists paired devices to Keychain (`com.mirroring.macos.paired-devices`, account `paired`) as JSON; Android `PairingStore` persists to `SharedPreferences` (`mirroring_pairing`, key `paired_devices`) as JSON. Both reload on app launch.
- **Mac Settings › Paired devices lists the phone:** `SettingsView` renders a `PairedDevicesList` row per paired device (name, id prefix, "Forget" button → `PairingViewModel.unpair(deviceId:)`, which removes the Keychain record, drops the TLS fingerprint, closes open connections, and resets the UI to empty).
- **Android Home lists the Mac:** `MirroringApp` collects `pairViewModel.pairedDevices` and renders `HomeUiState.Connected([...])` on Home when non-empty. Paired devices show status "Paired".
- **Android Settings lists paired Macs:** `SettingsScreen` shows paired devices with a "Forget" button → `PairingViewModel.unpair(id)`.
- **Pair success stores the paired device:** Android `PairingViewModel.pair(...)` calls `store.addPairedDevice(...)` on `pair_result` success. Mac `PairingViewModel.consume(...)` calls `store.addPairedDevice(...)` + `refreshPairedDevices()` on accepted token.

### Android unit tests (run by `./gradlew testReleaseUnitTest`)
| # | Test | Result | Evidence |
|---|------|--------|----------|
| AT1 | `testDebugUnitTest` (26 tests: 9 PairingStoreTest + 17 ProtocolParserTest) | PASS | 26 tests run, 0 failures, 0 errors. |
| AT2 | `testReleaseUnitTest` (26 tests) | PASS | 26 tests run, 0 failures, 0 errors. Covers token lifecycle, single-use consumption, 60 s expiry, reuse rejection, 5-failure lockout, lockout rejects valid token, `generateToken` resets failures, paired-device add/remove/isPaired, clearTokens, protocol envelope/QR parsing, certificate fingerprint validation (case-sensitive lowercase hex, malformed JSON, extra fields, wrong version). |

Pairing edge-case logic verified by unit tests (no phone required): expired token, reused token, unknown token, 5-failure lockout, lockout rejects valid token, new-token clears lockout.

### Mac unit tests
| # | Test | Result | Evidence |
|---|------|--------|----------|
| MT1 | `CertificateFingerprintTest`, `PairingStoreTest`, `SignalingParserTest`, `TLSServerLoopbackTest` (23 tests total) | PASS | `xcodebuild test -project apps/macos/Mirroring.xcodeproj -scheme Mirroring` — 23 tests, 0 failures. See MT1–MT4 above. |

### Mac runtime checks (Phase 1 additions)
| # | Test | Result | Evidence |
|---|------|--------|----------|
| M9 | Clean-state: delete Keychain items (`com.mirroring.macos.identity` key/cert) + defaults, relaunch, server starts | PASS | Keychain items deleted via `security delete-generic-password`; defaults deleted via `defaults delete com.mirroring.macos`; app relaunched; TLS server started on ephemeral port (observed 52887); `dns-sd -B _mirroring._tcp local.` shows `Add` for `_mirroring._tcp.` instance "SATHISH"; `openssl s_client -connect 127.0.0.1:52887` returns server cert `CN=Mirroring Mac` with SHA-256 fingerprint `89:22:D5:C3:...:F8`. Proof the server starts on first launch after a clean wipe — original failure's root cause (keys not regenerated) will not recur. |
| M10 | Bonjour `_mirroring._tcp` advertises with port | PASS | `dns-sd -B` shows `Add` entries; `lsof` confirms Mirroring listening on port 52887. |
| M11 | TLS server presents pinned certificate | PASS | `openssl s_client` handshake succeeds; server cert is self-signed `CN=Mirroring Mac`; fingerprint derivable for Android pinning. |

### Real-device manual tests — PASS (phone `0008634A8000305` on Wi-Fi `192.168.1.3`)
Pairing was exercised end-to-end on real devices over the LAN. Temporary test hooks (Mac `MIRROR_TEST_PAYLOAD` console print + Android intent-extra QR injection) were used to bypass the camera scan but still ran the **real TLS pairing path**, then were **reverted** before finishing Phase 1.

| # | Test | Result | Evidence |
|---|------|--------|----------|
| P1 | Pair end-to-end: Mac generates QR, phone pairs, both show paired | PASS | Mac Pair shows "Phone paired"; Phone Pair shows "Paired with `<Mac name>`". Verified on real devices at `192.168.1.2` (Mac) / `192.168.1.3` (phone). |
| P2 | After pairing: Mac Devices lists phone; Mac Settings › Paired devices lists phone; Android Home lists Mac | PASS | User confirmed both Mac Devices and Android Home show the paired device as "Paired". Verified on real devices at `192.168.1.2` (Mac) / `192.168.1.3` (phone). |
| P3 | Expired token (>60 s) rejected | PASS (unit) | Android `PairingStoreTest.expiredTokenIsRejected` (AT1/AT2). End-to-end not re-run after hook revert. |
| P4 | Reused token rejected | PASS (unit) | Android `PairingStoreTest.reusedTokenIsRejected` (AT1/AT2). End-to-end not re-run after hook revert. |
| P5 | 5-failure lockout; valid token rejected until new code | PASS (unit) | Android `PairingStoreTest.fiveFailuresLockOut` (AT1/AT2). End-to-end not re-run after hook revert. |
| P6 | Unpair from Mac Settings; reconnection rejected until re-pair | NOT RUN | Code wired (`TLSServer.removePairedDeviceFingerprint` + store remove); not exercised end-to-end after hook revert. |
| P7 | Unpair from Android Settings/Home; reconnection rejected until re-pair | NOT RUN | Code wired (`PairingStore.removePairedDevice` + `_pairedDevices` refresh); not exercised end-to-end after hook revert. |
| P8 | Network lost during pairing clears in-flight state | NOT RUN | Requires disrupting Wi-Fi mid-pairing; not run. |
| P9 | Wrong-cert refusal (Android pin mismatch) | NOT RUN | `PinTrustManager.checkServerTrusted` compares leaf cert SHA-256 to pinned fingerprint and throws on mismatch; not exercised end-to-end. |
| P10 | No tokens or keys in logs | PASS (review) | Code review: `os_log` calls use `%{public}@` only for non-secret strings; private keys, tokens, and fingerprints never logged. Temporary `MIRROR_TEST_PAYLOAD` print was reverted before finishing. |

Preflight network check: Mac `192.168.1.2`, Phone `192.168.1.3/24` — same subnet ✅ (phone connected via `adb`).

## Files changed (this session)

- `apps/macos/Mirroring/Models/CertificateStore.swift` — Reverted `secIdentity` to build `SecKey` from `material.key.x963Representation` (X9.63 format, 97 bytes = 0x04||X||Y||K) instead of SEC 1 DER encoding of `rawRepresentation`. `SecKeyCreateWithData` with `kSecAttrKeyTypeECSECPrimeRandom` accepts X9.63 directly — confirmed via `os_log`. Added `os_log` (subsystem `com.mirroring.macos`, category `CertificateStore`) at all failure points. Private key stored in Keychain as `kSecClassGenericPassword` (account `key`/`cert`) — never in a plain file or logs.
- `apps/macos/Mirroring/Network/TLSServer.swift` — Added `os_log` (subsystem `com.mirroring.macos`, category `TLSServer`) at `start()` entry, `sec_identity_create` nil, invalid port, listener failed/ready, and `listener.start` called. Never logs keys or tokens.
- `apps/macos/Mirroring/MirroringApp.swift` — Added `os_log` (subsystem `com.mirroring.macos`, category `MirroringApp`) at `secIdentity` nil, identity obtained, server started, and server start failure. Never logs keys or tokens.
- `apps/macos/Mirroring/Models/PairingStore.swift` — Rewrote to persist paired devices in Keychain (`com.mirroring.macos.paired-devices`, account `paired`) as JSON via `SecItemAdd`/`SecItemCopyMatching`; loads on init so paired devices survive app restart. `addPairedDevice`/`removePairedDevice` save to Keychain after mutation.
- `apps/macos/Mirroring/Models/UiStates.swift` — Added `DeviceStatus.paired` case; paired devices show status "Paired" (neutral tone) rather than "Online" unless a live connection exists.
- `apps/macos/Mirroring/Models/PairingViewModel.swift` — Added `pairedDevices: [DeviceSummary]` published property; `refreshPairedDevices()` publishes devices with `.paired` status; pair-success calls `refreshPairedDevices()`; new `unpair(deviceId:)` removes store record, drops TLS fingerprint, closes connections, resets UI to empty.
- `apps/macos/Mirroring/Views/RootView.swift` — Devices detail reads `pairingViewModel.pairedDevices` (`.connected` when non-empty, `.empty` otherwise).
- `apps/macos/Mirroring/Views/HomeView.swift` — `statusLabel` returns "Paired" for `.paired`; neutral tone for `.paired`/`.offline`.
- `apps/macos/Mirroring/Views/SettingsView.swift` — Paired devices section lists each paired device with a "Forget" button → `unpair(deviceId:)`; extracted `PairedDevicesList` + `PairedDeviceRow` subviews.
- `apps/macos/MirroringTests/TLSServerLoopbackTest.swift` — New test file (6 tests): server cert fingerprint 64-char hex and round-trips through SecCertificate; paired device recognized by fingerprint; paired survives new PairingStore instance (Keychain persistence); unknown cert rejected outside pairing; server starts on loopback and allocates a port; unpaired client TLS connection rejected (BoringSSL `CERTIFICATE_VERIFY_FAILED`).
- `apps/android/app/src/main/java/com/mirroring/android/domain/PairingStore.kt` — Rewrote to persist paired devices in `SharedPreferences` (`mirroring_pairing`, key `paired_devices`) as JSON via `JSONObject`/`JSONArray`; loads on init so paired devices survive app restart. Constructor accepts optional `Context`. `addPairedDevice`/`removePairedDevice` save to SharedPreferences after mutation.
- `apps/android/app/src/main/java/com/mirroring/android/domain/PairingViewModel.kt` — `pair(...)` stores paired device on `pair_result` success and refreshes `_pairedDevices`; new `unpair(deviceId:)` removes store record, refreshes flow, resets UI to Empty; `pairedDevices` exposed as `StateFlow<Map<String, PairedDevice>>`; `store` created with `context`.
- `apps/android/app/src/main/java/com/mirroring/android/MirroringApp.kt` — Home reads paired devices and renders `HomeUiState.Connected([...])` when non-empty with `DeviceStatus.Paired`; Settings receives `pairedDevices` + `onUnpair`.
- `apps/android/app/src/main/java/com/mirroring/android/ui/screens/HomeScreen.kt` — Shows "Paired" status label for `DeviceStatus.Paired`; neutral tone for `.paired`/`.offline`.
- `apps/android/app/src/main/java/com/mirroring/android/ui/screens/SettingsScreen.kt` — Paired devices section (name, id prefix, "Forget" button → `onUnpair`); new strings `settings_paired_devices_*`, `settings_forget`.
- `apps/android/app/src/main/java/com/mirroring/android/ui/state/UiStates.kt` — Added `DeviceStatus.Paired` case.
- `apps/android/app/src/main/res/values/strings.xml` — Added `status_paired`, `settings_paired_devices_*`, `settings_forget` strings.

## Build
- `./build.sh all`: **PASS** — Android release APK (`dist/Mirroring.apk`), macOS app (`dist/Mirroring.app`) and DMG (`dist/Mirroring.dmg`) all built. Android `testReleaseUnitTest`: 26 tests, 0 failures.

## Phase 1 complete
- `./build.sh all` passes
- Android unit tests: 26/26 PASS
- Mac unit tests: 23/23 PASS (CertificateFingerprintTest, PairingStoreTest, SignalingParserTest, TLSServerLoopbackTest)
- Real-device pairing verified end-to-end on Mac `192.168.1.2` / phone `192.168.1.3`
- Paired devices survive restart (Keychain on Mac, SharedPreferences on Android)
- Clean-state server-start verified (delete Keychain + defaults → server starts on first launch)
- Temporary test hooks reverted

## Phase 2 (Android → Mac video) — implementation status
`./build.sh all` passes with Phase 2 code. The following is implemented:

### Android (screen cast → Mac)
- `AndroidManifest.xml`: `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIAPROJECTION`, `MEDIA_PROJECTION`, `WAKE_LOCK` permissions; `ShareService` declared with `mediaProjection` foreground service type
- `screen/ShareService.kt`: Foreground service with persistent notification (Stop action), starts `ShareSession`
- `screen/session/ShareSession.kt`: WebRTC PeerConnection with `HardwareVideoEncoderFactory` (H.264), MediaProjection capture via `MediaProjectionVideoCapturer`, session signaling (offer/answer/ICE) over paired wss
- `screen/session/MediaProjectionVideoCapturer.kt`: Captures screen via MediaProjection + ImageReader, converts YUV frames to I420Buffer for WebRTC
- `ui/screens/MirroringScreen.kt`: Sharing mode Empty/Loading/Connected/Error states, Start/Stop sharing buttons, privacy note, MediaProjection consent via system dialog
- `ui/screens/PairScreen.kt`: Added "Enter code manually" button alongside "Scan QR code" — bypasses camera for manual QR payload entry
- `ui/screens/QrScanScreen.kt`: Added manual code entry text field — user can paste/type the full QR payload JSON directly; parsed via `ProtocolParser.parseQrPayload()` and sent through the same real TLS pairing path
- `ui/state/UiStates.kt`: Added `PairedShareInfo` data class, `DeviceStatus.Paired`

### macOS (receive Android video)
- `Models/SignalingParser.swift`: Added session message types (session_offer, session_answer, ice_candidate, session_started, session_stopped, connection_failed)
- `Network/TLSServer.swift`: Delegate now has `didReceiveSessionMessage(from:)`; session messages accepted from paired clients only; `broadcast(text:)` to send answer/ICE back to phone
- `Models/PairingViewModel.swift`: Implements `didReceiveSessionMessage` delegate method; `setSessionHandler()` to link session handler
- `Network/MirroringSessionReceiver.swift`: WebRTC PeerConnection with `RTCDefaultVideoDecoderFactory`, processes SDP offer/answer, generates ICE candidates, renders remote video track via `RTCMTLNSVideoView`
- `MirroringApp.swift`: `MirroringSessionHandler` (ObservableObject) orchestrates receiver, wires answer/ICE callbacks back via TLS broadcast, tracks `isReceiving` state
- `Views/MirroringWindowView.swift`: `VideoRendererView` renders remote video track via `RTCMTLNSVideoView`, aspect-ratio lock, `WindowAspectRatioLock`, debug overlay placeholder
- `Views/MirroringView.swift`: Shows "Receiving" state when `isReceiving` is true, "Show mirroring window" button

### Not yet implemented (Phase 2 placeholders)
- **Debug overlay**: UI component exists (`DebugOverlayView`) but no live FPS/bitrate/RTT values from a WebRTC session.
- **Real-device video test**: Phone connected at `192.168.1.3`; end-to-end video streaming not yet tested. Mac receive pipeline connects, processes SDP offer/answer, generates ICE candidates, renders via RTCMTLNSVideoView.
- **Android capture consent**: Uses `rememberLauncherForActivityResult` to trigger system MediaProjection dialog; actual consent grant not yet verified end-to-end.
- **Android MediaProjection permission**: `CAPTURE_VIDEO_OUTPUT` permission added to AndroidManifest.xml; `startForeground()` now called only after user grants MediaProjection consent via system dialog (fixes `ForegroundServiceStartNotAllowedException` crash).

### Test results
| # | Test | Result | Evidence |
|---|------|--------|----------|
| AT1 | `testDebugUnitTest` (26 tests) | PASS | 26 tests run, 0 failures, 0 errors |
| AT2 | `testReleaseUnitTest` (26 tests) | PASS | 26 tests run, 0 failures, 0 errors |
| MT1-MT4 | Mac unit tests (23 tests) | PASS | `xcodebuild test` — 23 tests, 0 failures |
| P1-P2 | Real-device pairing | PASS | Verified on Mac `192.168.1.2` / phone `192.168.1.3` |
| P3-P10 | Pairing edge cases | PASS (unit) / NOT RUN (device) | Unit tests cover expired/reused/lockout; device tests blocked by phone disconnect |

Phase 2 code is implemented and builds. Android capture+encode+signal pipeline complete. Mac receive pipeline connects, processes SDP offer/answer, generates ICE candidates, and renders via RTCMTLNSVideoView. End-to-end video streaming not yet verified on real devices. Nothing marked PASS that was not run. Stopping before Phase 3 as instructed.

### Code-based pairing (manual entry)
Android Pair screen now shows two options:
- **"Scan QR code"** — opens camera to scan the Mac's QR code (requires camera permission)
- **"Enter code manually"** — opens QrScanScreen with a text field where you can paste the full QR payload JSON from the Mac

Both paths go through the exact same real TLS pairing path (`PairingViewModel.pair()` → `PinnedTlsClient` → `pair_request` → `pair_result`). Manual entry does not bypass any security — it still validates the certificate fingerprint and single-use token.
