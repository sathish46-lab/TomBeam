# Mirroring — architecture

Status: Phase 0. `AGENTS.md` is the source of truth.

## Scope

LAN-only, view-only screen mirroring with two native apps:

- Android phone (Kotlin, Jetpack Compose, MediaProjection, minSdk 29, compile/targetSdk 36).
- macOS (Swift, SwiftUI, ScreenCaptureKit, macOS 14+, Apple Silicon).

Directions, one at a time: Android → Mac first, then Mac → Android. Out of scope for v1: remote touch, audio, clipboard, file transfer, cloud, accounts.

## System context

- **Mac** is both the signaling server and the device that advertises itself with Bonjour as `_mirroring._tcp`. Android discovers it with `NsdManager`.
- **Android** is the signaling client and connects to the Mac on the local network.
- All traffic stays on the local network. There are no cloud services, no accounts, no STUN/TURN, and no internet relay.
- Video uses WebRTC's hardware encoder/decoder factories (H.264 first). No separate MediaCodec or VideoToolbox pipeline is written.

## Components

### macOS app (`apps/macos`, XcodeGen, scheme `Mirroring`)

- SwiftUI shell and design system.
- Bonjour advertiser for `_mirroring._tcp` (Phase 1).
- WebSocket signaling server over TLS (`wss`), with a server certificate whose fingerprint appears in the pairing QR (Phase 1).
- Pairing store in Keychain (Phase 1).
- ScreenCaptureKit capture source (Phase 3) surfaced through the Screen Recording permission state.
- WebRTC peer session using the SPM `stasel/WebRTC` package (Phase 2/3).
- Separate video window used when receiving Android video (Phase 2).

### Android app (`apps/android`, Gradle, module `app`)

- Jetpack Compose shell and design system.
- `NsdManager` discovery of `_mirroring._tcp` (Phase 1).
- WebSocket signaling client over pinned TLS (Phase 1).
- Pairing store and device keys in Android Keystore (Phase 1).
- MediaProjection capture, requested with user consent every session (Phase 2), in a foreground service of type `mediaProjection` with a persistent notification and Stop action.
- WebRTC peer session using `io.github.webrtc-sdk:android` (Phase 2/3).
- Video rendering surface for Mac → Android (Phase 3).

## Signaling protocol

- Transport: JSON text messages over WebSocket (`wss://`), port advertised via Bonjour. Mac is the server.
- Schema: `shared/protocol/signaling-schema.json` (JSON Schema draft 2020-12).
- Envelope on every message: `type`, `version`, `device_id`.
- Session messages additionally require `session_id`: `session_offer`, `session_answer`, `ice_candidate`, `session_started`, `session_stopped`, `connection_failed`.
- Nine message types in v1: `device_announce`, `pair_request`, `pair_result`, `session_offer`, `session_answer`, `ice_candidate`, `session_started`, `session_stopped`, `connection_failed`.
- Message meanings:
  - `device_announce` — sender presents its name, platform and app version on an existing connection.
  - `pair_request` — Android sends the scanned one-time token plus its device name and device certificate fingerprint.
  - `pair_result` — Mac accepts or rejects pairing; rejection carries a reason such as `invalid_token`, `expired_token` or `too_many_attempts`.
  - `session_offer` / `session_answer` — SDP offer and answer, with the session direction (`android_to_mac` or `mac_to_android`).
  - `ice_candidate` — host ICE candidate for the session. No STUN/TURN, so only local candidates are expected.
  - `session_started` — the session is active. `session_stopped` — the session ended, with a reason (`user_stopped`, `capture_stopped`, `permission_revoked`, `peer_disconnected`, `connection_lost`, `error`).
  - `connection_failed` — a session-level failure with a machine-readable code and a plain-language message.
- Unknown `type`, wrong `version`, missing `device_id`/`session_id`, or extra fields are protocol errors and are rejected.
- The QR payload (not a WebSocket message) is defined in the schema as `qr_pairing_payload`: `v`, `mac_device_id`, `fingerprint_sha256`, `token`, `expires_at`. The QR encodes the Mac's certificate fingerprint and a one-time token. Pairing is QR only; there is no PIN fallback.

## Security model

- **TLS everywhere:** all signaling runs over `wss`. The Mac presents a server certificate; the pairing QR carries its SHA-256 fingerprint. The Android app pins that certificate fingerprint for the connection and refuses mismatches.
- **QR-only pairing:** the Mac shows a QR code containing its certificate fingerprint and a one-time token. The token is single-use and expires after 60 seconds. The Mac allows at most 5 failed pairing attempts, after which pairing is locked until a new QR/token is generated. Expired, reused, or unknown tokens fail with `pair_result`.
- **Device identity and keys:** each app creates a device key pair and self-signed device certificate on first launch and stores it in Android Keystore / macOS Keychain. The Android device certificate fingerprint travels in `pair_request`; the Mac records it as the paired device identity. Post-pairing connections are only accepted from paired devices (device ID plus certificate fingerprint match); unpaired devices are rejected. Exact TLS client-certificate binding is implemented in Phase 1 and covered by unit tests.
- **Storage:** private keys never leave Keychain / Android Keystore. Paired-device records hold device ID, display name, platform and certificate fingerprint. No account or cloud backup.
- **Passwords/keystores for the Android release build** come from the environment as required by `AGENTS.md`: `MIRROR_KEYSTORE`, `MIRROR_KS_PASS`, `MIRROR_KEY_ALIAS`. `build.sh` generates and owns `~/.mirroring-signing/`; the keystore is outside the repo and must be backed up. Passwords are never committed.
- **Failure handling:** protocol violations close the connection; pairing errors return `pair_result` with a reason; session errors send `connection_failed`/`session_stopped`. Logs avoid tokens and key material.

## Direction 1: Android → Mac (Phase 2)

1. Android requests MediaProjection consent every time a session starts. Without consent no capture starts; the UI reports the denied-consent error.
2. Android starts a foreground service of type `mediaProjection` with a persistent notification containing a Stop action. Android shows the sharing status screen (privacy note, Stop button); the phone does not display its own video.
3. Android captures the display (rotated correctly; handle configuration changes), hands frames to WebRTC's hardware H.264 encoder, and streams to the Mac over the LAN.
4. If the system ends capture (revoked consent, another app takes over, service stopped), the MediaProjection callback tears the session down cleanly, notifies the Mac with `session_stopped`, stops the foreground service and removes the notification.
5. The Mac receives the stream and displays the phone video in its own window, preserving the phone's aspect ratio. The Mac's Mirroring screen shows that it is receiving from the phone. Debug overlay shows FPS, bitrate and RTT from real measurements.
6. Signaling stays available on the existing WebSocket for offer/answer/ICE; no STUN/TURN servers are used.

## Direction 2: Mac → Android (Phase 3)

1. The Mac checks Screen Recording permission. If denied, the Mac Mirroring screen shows the permission callout with an "Open System Settings" button that deep-links to the Screen Recording pane. No capture starts while denied.
2. When granted, the Mac captures with ScreenCaptureKit, encodes with WebRTC's hardware H.264 encoder (VideoToolbox) and sends the stream to the paired Android phone.
3. The Mac shows sharing status (peer name, "Sharing this Mac's screen", Screen Recording: Allowed, Stop button). The Mac does not show its own captured video; the video is shown on the phone.
4. The Android phone displays the Mac's video with correct aspect ratio, a Stop button and the debug overlay (FPS, bitrate, RTT from real measurements).
5. If permission is revoked or capture stops, the Mac ends the session cleanly and notifies the phone with `session_stopped` (reason `permission_revoked` or `capture_stopped`).

## Discovery

- Mac advertises `_mirroring._tcp` via Bonjour; the advertised service includes the signaling port. Android browses with `NsdManager`.
- The Mac's Info.plist carries `NSLocalNetworkUsageDescription` and `NSBonjourServices = ["_mirroring._tcp"]`; Android's manifest adds network permissions when networking lands in Phase 1 (not in Phase 0).
- Discovery only finds candidates. Actual connections still require TLS pinning and pairing checks.

## Phases

- **Phase 0 (this phase):** docs, design, protocol schema, both app shells with UI states/previews, appearance persistence, icons, pinned dependencies (WebRTC declared), `./build.sh` passing. No networking, capture, or unit tests yet. Runtime shows honest Empty states; navigation works; backend actions are inert.
- **Phase 1:** discovery and QR-only pairing, TLS pinning, device key/cert storage, protocol codec, unit tests for protocol parsing and pairing. Pair code state (QR rendering, countdown) and camera scanning.
- **Phase 2:** Android → Mac video. MediaProjection consent, foreground service + notification, WebRTC host candidate session, Mac video window, debug overlay.
- **Phase 3:** Mac → Android video. ScreenCaptureKit, Screen Recording permission state with Settings deep link, phone video view, debug overlay.
- **Phase 4:** reconnect, rotation, adaptive quality, polish. Targets: 1080p max, 30 FPS, 4–8 Mbps. Measure latency on real devices; no unmeasured numbers.

## Performance targets

- Resolution capped at 1080p, 30 FPS, 4–8 Mbps.
- Hardware encoder/decoder through WebRTC factories, H.264 first.
- Debug overlay reports FPS, bitrate and RTT from the live session. Latency is measured on real devices before any claim is made.

## Build and layout

- Root script `build.sh` builds Android APK and macOS app + DMG into `dist/`; it is not modified.
- Android: `apps/android` with Gradle wrapper; module `app`; package/applicationId `com.mirroring.android`; release signing from `MIRROR_KEYSTORE`, `MIRROR_KS_PASS`, `MIRROR_KEY_ALIAS`. `./gradlew clean testReleaseUnitTest assembleRelease` is run by the script. Test sources arrive in Phase 1, so Phase 0's test task runs with no tests.
- macOS: `apps/macos/project.yml` generates `Mirroring.xcodeproj`; scheme/product/project `Mirroring`; bundle ID `com.mirroring.macos`; deployment macOS 14.0; arm64; ad-hoc signed by the script. SPM package `stasel/WebRTC` pinned at `150.0.0`.
- Pinned versions are recorded in `apps/android/gradle/libs.versions.toml`, `apps/macos/project.yml`, and the toolchain table below.

### Toolchain pins (Phase 0)

| Component | Version |
|---|---|
| JDK | 17 |
| Gradle | 8.14.9 |
| Android Gradle Plugin | 8.13.2 |
| Kotlin / Compose compiler plugin | 2.2.21 |
| Compose BOM | 2025.10.01 (material3 1.4.0, ui 1.9.4) |
| activity-compose | 1.11.0 |
| navigation-compose | 2.9.5 |
| lifecycle-runtime-compose | 2.9.4 |
| core-ktx | 1.17.0 |
| WebRTC Android | `io.github.webrtc-sdk:android:150.7871.10` |
| WebRTC macOS (SPM) | `stasel/WebRTC` exact `150.0.0` |
| XcodeGen | 2.49.1 |
| Swift language mode | 5.0 |
| macOS deployment target | 14.0 |

WebRTC versions are pinned to the same Chrome M150 milestone (`150.7871.10` Android, `150.0.0` macOS).

## Testing strategy

- Protocol parsing and pairing unit tests are required by `AGENTS.md`; they land with the implementation in Phase 1 (Kotlin/JVM unit tests run by `testReleaseUnitTest`; Swift tests through a test target once parsing/pairing exists).
- Phase 0 verification is buildable artifacts plus manual launch/navigation/appearance checks; see the Phase 0 checklist in the handoff.
- Integration and latency checks happen on real devices in Phases 2–4. Nothing is marked tested without running it.

## Untested / known limitations in Phase 0

- No discovery, pairing, TLS, capture, WebRTC session code exists yet. WebRTC dependencies are declared and linked but unused by UI code.
- UI Loading/Error/Connected states are exercised only in previews, not in the running app.
- Manual device/emulator checklist and macOS runtime launch are reported with whatever was actually run; anything not run is listed as untested in the handoff.
