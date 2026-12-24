# Mirroring — architecture

Status: Transition. Discovery, pairing and TLS signaling are implemented. The media path is being migrated from WebRTC to the raw H.264/HEVC pipeline below. `AGENTS.md` is the source of truth.

## Scope

LAN-only, view-only screen mirroring with two native apps:

- Android phone (Kotlin, Jetpack Compose, MediaProjection, minSdk 29, compile/targetSdk 36).
- macOS (Swift, SwiftUI, ScreenCaptureKit, macOS 14+, Apple Silicon).

Directions, one at a time: Android → Mac first, then Mac → Android. Out of scope for v1: remote touch, clipboard, file transfer, cloud, accounts. Audio is in scope: captured with AudioPlaybackCaptureConfiguration on the MediaProjection; blocked apps yield silence.

## System context

- **Mac** is both the signaling server and the device that advertises itself with Bonjour as `_mirroring._tcp`. Android discovers it with `NsdManager`.
- **Android** is the signaling client and connects to the Mac on the local network.
- **Signaling** is JSON over WebSocket (`wss`). No SDP, ICE, STUN or TURN.
- **Media** is raw H.264/HEVC over encrypted UDP datagrams on Wi-Fi. UDP avoids TCP/WebSocket head-of-line blocking: one lost packet must not stall later frames.
- **USB** is a separate transport module that carries the same codec and media packet format through the adb tunnel. Removing the USB module must not break Wi-Fi.
- All traffic stays on the local network. There are no cloud services, accounts, or internet relays.

## Media pipeline (Wi-Fi, raw H.264/HEVC)

### Codec

- H.264 is required: Constrained Baseline or Main profile, no B-frames, 8-bit 4:2:0, max 1920×1080 at 30 FPS, Level 4.0 minimum for 1080p30.
- HEVC is optional and used only when both peers negotiate it in `session_offer`/`session_answer`. H.264 remains the fallback.
- Encoding and decoding use hardware: Android `MediaCodec`, macOS `VideoToolbox`.
- Encoder settings for latency: CBR (`BITRATE_MODE_CBR`), 1–2 s IDR interval, `KEY_LOW_LATENCY` / real-time keys where supported, surface input on Android, `kVTCompressionPropertyKey_RealTime = true`, `AllowFrameReordering = false` on macOS. SPS/PPS precede every IDR.
- Decoder settings: low-latency mode, immediate presentation, no frame reordering. Drop stale frames instead of building a queue; on unrecoverable loss, wait for the next IDR.

### UDP packet format

- One UDP socket per peer carries video, audio and control packets; packets are multiplexed by a type field.
- The clear 28-byte header is: version (1), packet type (1: video/audio/ping/pong/keyframe_request), flags (1: keyframe/end-of-frame/config), codec (1), 32-bit sequence, 32-bit timestamp (90 kHz for video, ms for ping/pong), 32-bit SSRC, 32-bit frame sequence, 16-bit fragment index, 16-bit fragment count, 16-bit payload length, reserved (2), all multibyte fields big-endian.
- H.264 packetization: single NAL unit, STAP-A for SPS/PPS, FU-A for large NAL units. Audio uses its own access-unit framing.
- Total datagram size is capped at 1200 bytes to avoid IP fragmentation, leaving 1156 bytes for plaintext payload after the 28-byte header and 16-byte GCM tag. Large IDR frames are fragmented and paced rather than dumped in one burst.
- The phone sends with its offered SSRC. The Mac sends with the reversed SSRC (`offer.ssrc ^ 0xFFFFFFFF`). Each sender keeps one monotonic sequence across all packet types; each receiver validates the peer SSRC, source port, and replay window.
- Sending is non-blocking. If the sender falls behind, it drops capture frames before encoding and requests/scales quality; it must never block capture, encode, or UI threads.

### Security

- Signaling runs over mTLS (`wss`) with certificate pinning; only paired devices reach session messages.
- Each session generates a random 256-bit AES key and 32-bit salt, delivered in the TLS-protected `session_offer`; key material is never logged.
- Every media datagram is encrypted with AES-256-GCM. The 96-bit nonce is `salt(4) || ssrc(4) || sequence(4)` (each big-endian), and the 28-byte clear header is authenticated as AAD.
- The receiver enforces a replay window, binds the media flow to the session's expected source port (the offer's `media_port`) and signaling-learned host, and discards packets that fail authentication or belong to another session.
- Keys are single-session. A new session always gets a new key and salt.

### Loss recovery and jitter

- Receiver jitter buffer target: 0–1 frame (about 0–33 ms), drained immediately.
- Sequence gaps or missing fragments discard the incomplete frame. Because later P-frames depend on a lost frame, the receiver sends `keyframe_request` and drops dependent frames until the next IDR arrives.
- `keyframe_request` is sent over the authenticated control channel (UDP control packet or TLS signaling) and is rate-limited.
- Frame pacing avoids Wi-Fi queue bloat. Stale frames are dropped before display rather than queued.
- A UDP ping/pong control exchange measures media-path RTT for the debug overlay. Latency claims require real-device measurement.

### Audio

- Audio uses the same UDP session and encryption, with its own packet type and timestamps. Its SSRC allocation is finalized when audio is implemented; video must remain unaffected.
- First codec: AAC-LC, 48 kHz, mono or stereo, about 128 kbps, encoded with Android MediaCodec and decoded with AudioToolbox/AVAudioConverter on macOS. Audio jitter tolerance may be slightly larger than video; presentation timestamps keep audio and video aligned.
- Android captures with `AudioPlaybackCaptureConfiguration`; blocked apps yield silence, detected after a few seconds of zero samples. The app never requests audio focus.

### USB transport

- The USB module reuses the same codec, packetizer, encryption and decoder/encoder pipeline.
- Transport is over the adb tunnel (fixed local ports) rather than LAN; the Wi-Fi UDP module must remain independent so removing USB does not break Wi-Fi.

## Components

### macOS app (`apps/macos`, XcodeGen, scheme `Mirroring`)

- SwiftUI shell and design system.
- Bonjour advertiser for `_mirroring._tcp`.
- TLS WebSocket signaling server with pinned server certificate.
- Keychain pairing store.
- Raw media engine: Network.framework UDP sockets, packetizer/encryptor, VideoToolbox H.264/HEVC encoder and decoder, Metal-backed video view, audio decode/playback.
- ScreenCaptureKit capture source (Mac → Android) with Screen Recording permission state.
- Separate mirroring window that preserves the sender's aspect ratio.

### Android app (`apps/android`, Gradle, module `app`)

- Jetpack Compose shell and design system.
- `NsdManager` discovery of `_mirroring._tcp`.
- Pinned TLS WebSocket signaling client.
- Android Keystore device identity and pairing store.
- MediaProjection capture with consent every session, foreground service of type `mediaProjection`, persistent Stop notification, rotation handling.
- Raw media engine: MediaCodec H.264/HEVC encoder and decoder, UDP socket and packetizer/encryptor, video SurfaceView/TextureView, audio capture/encode.
- USB transport module over adb.

## Signaling protocol

- Transport: JSON text messages over WebSocket (`wss`) using pinned TLS; Mac is the server.
- Schema: `shared/protocol/signaling-schema.json` (JSON Schema draft 2020-12, protocol version 2).
- Envelope on every message: `type`, `version`, `device_id`. Session messages also require `session_id`.
- Message types: `device_announce`, `pair_request`, `pair_result`, `session_offer`, `session_answer`, `keyframe_request`, `session_started`, `session_stopped`, `connection_failed`.
- Message meanings:
  - `device_announce` — name, platform and app version on an existing connection.
  - `pair_request` / `pair_result` — QR token exchange (single-use, 60 s expiry, max 5 failures); rejection reason is machine-readable.
  - `session_offer` — sender proposes direction, transport (`wifi` or `usb`), its media UDP `media_port`, video parameters (codec, profile, level, width, height, fps, bitrate, keyframe interval), audio parameters, and the per-session AES-GCM key/salt/SSRC.
  - `session_answer` — receiver accepts or narrows the media parameters and supplies its own `media_port`.
  - `keyframe_request` — receiver asks the sender for an IDR after loss or decode failure.
  - `session_started` / `session_stopped` — session lifecycle with reasons (`user_stopped`, `capture_stopped`, `permission_revoked`, `peer_disconnected`, `connection_lost`, `error`).
  - `connection_failed` — session-level failure with a code and plain-language message.
- No `ice_candidate`, SDP blobs, STUN or TURN exist in version 2.
- Unknown `type`, wrong `version`, missing required fields, or extra fields are protocol errors and close the connection.
- QR payload (out of band): `v`, `mac_device_id`, `fingerprint_sha256`, `token`, `expires_at`. Pairing is QR only; the derived 9-digit check code is for visual confirmation, not a pairing path (manual entry remains behind the disabled build flag).

## Security model

- **TLS everywhere for signaling:** `wss` with the Mac certificate fingerprint pinned from the QR. Unpaired clients are rejected at the TLS layer outside pairing.
- **Pairing:** one-time token, 60 s expiry, single use, max 5 failed attempts, lockout until a new code. Check code is derived from `SHA-256(token ‖ fingerprint)`.
- **Device identity:** each app creates a P-256 key and self-signed certificate on first launch, stored in Android Keystore / macOS Keychain. Device ID is the first 32 hex characters of the certificate SHA-256 fingerprint. Certificates are bound to the TLS handshake and checked against JSON claims.
- **Media encryption:** AES-256-GCM per datagram with per-session keys, replay protection, and source binding as described above. Key material is never logged.
- **Storage:** private keys never leave Keychain / Android Keystore. Paired-device records hold device ID, name, platform and certificate fingerprint.
- **Release signing:** from `MIRROR_KEYSTORE`, `MIRROR_KS_PASS`, `MIRROR_KEY_ALIAS`; build script owns `~/.mirroring-signing/` outside the repo.
- **Failure handling:** protocol violations close the connection; session errors send `connection_failed`/`session_stopped`; logs avoid tokens and key material.

## Direction 1: Android → Mac

1. Android requests MediaProjection consent every session; denied consent reports an error and starts no capture.
2. Android starts a `mediaProjection` foreground service with a persistent Stop notification and shows sharing status.
3. Android captures the display and AudioPlaybackCapture audio, encodes H.264 with MediaCodec using low-latency CBR settings, packetizes, encrypts and sends UDP datagrams to the Mac's advertised media port.
4. Mac negotiates via `session_offer`/`session_answer`, receives UDP, decrypts/authenticates, decodes with VideoToolbox and renders in its own aspect-ratio-preserving window. The Mac shows receiving status and a live FPS/bitrate/RTT overlay.
5. On capture end, revocation, Stop, or connection loss, the session stops cleanly, notifies the peer, and tears down service/notification/sockets.
6. The receiver sends `keyframe_request` on loss; stale frames are dropped.

## Direction 2: Mac → Android

1. Mac checks Screen Recording permission; if denied, shows the permission callout with an Open System Settings button and captures nothing.
2. When granted, Mac captures with ScreenCaptureKit, encodes H.264 with VideoToolbox (real-time, no reordering, CBR), packetizes/encrypts and sends UDP datagrams to the phone.
3. Mac shows sharing status (peer name, Screen Recording: Allowed, Stop button) without showing its own video.
4. Android receives the encrypted UDP stream, decodes with MediaCodec and displays the Mac screen with correct aspect ratio, Stop button and FPS/bitrate/RTT overlay.
5. Revoked permission or stopped capture ends the session cleanly and sends `session_stopped` with the appropriate reason.

## Discovery

- Mac advertises `_mirroring._tcp` with Bonjour; the advertised service includes the signaling port. Android browses with `NsdManager`.
- Mac Info.plist carries `NSLocalNetworkUsageDescription` and `NSBonjourServices = ["_mirroring._tcp"]`.
- Discovery only finds candidates. Connections still require TLS pinning and pairing. The peer IP used for UDP media is taken from the authenticated signaling connection, not trusted from JSON.

## Performance and latency targets

- 1080p max, 30 FPS, 4–8 Mbps; H.264 required, HEVC optional by negotiation.
- No B-frames, CBR, no TCP for Wi-Fi media, datagrams <= 1200 bytes, paced fragments, 0–1 frame video jitter buffer.
- Non-blocking capture, encode, send and receive paths; drop stale frames; bounded queues; never block UI or capture threads.
- Recover from packet loss with IDR requests; measure latency on real devices with the debug overlay (FPS, bitrate, media RTT). Do not claim unmeasured latency numbers.

## Phases

- **Phase 0:** docs, design, protocol, empty apps, `./build.sh` passing.
- **Phase 1:** discovery and pairing (QR only, TLS pinning, Keystore/Keychain identity, protocol parsing, unit tests). Implemented in the tree.
- **Phase 2:** Android → Mac raw H.264 pipeline: UDP media transport, encryption, packetizer, MediaCodec encode, VideoToolbox decode, Mac video window, debug overlay; remove WebRTC dependency.
- **Phase 3:** Mac → Android raw H.264 pipeline: ScreenCaptureKit, VideoToolbox encode, MediaCodec decode, phone video view, permission state.
- **Phase 4:** reconnect, rotation, adaptive quality, audio end-to-end, HEVC negotiation, polish.
- **USB module:** separate transport sharing codec and packet format; removable without affecting Wi-Fi.

## Build and layout

- Root `build.sh` builds Android APK and macOS app + DMG into `dist/`; do not rewrite without asking.
- Android: `apps/android` with Gradle wrapper, module `app`, applicationId `com.mirroring.android`; release signing from env vars above.
- macOS: `apps/macos/project.yml` generates `Mirroring.xcodeproj`; scheme/product/project `Mirroring`; bundle ID `com.mirroring.macos`; deployment macOS 14.0; arm64; ad-hoc signed by the script.
- Toolchain pins live in `apps/android/gradle/libs.versions.toml` and `apps/macos/project.yml`. WebRTC packages are removed as the media path migrates in Phase 2.

## Testing strategy

- Required unit tests: protocol parsing, pairing/token lockout, check-code derivation, packetizer/defragmenter (single NAL/STAP-A/FU-A), AES-GCM replay/window, and signaling v2 validation.
- Integration tests use an in-process fake sender/receiver over loopback UDP with real Mac handlers, plus TLS loopback pairing tests. No fake data is presented as a working device.
- Real-device checks: Android → Mac and Mac → Android latency, FPS, bitrate, rotation, permission denial, capture stop, packet-loss recovery, reconnect, and audio silence handling.
- Until measured on device, latency is unverified.

## Known limitations in the current tree

- The existing media code still uses WebRTC/session messages from protocol v1; migration to the raw UDP pipeline and protocol v2 is pending.
- No latency measurements have been taken on real devices for the new pipeline.
- USB transport and HEVC negotiation are planned, not implemented.
