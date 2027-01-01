# TomBeam — LAN-only screen mirroring

> ⚠️ **Dear Programmer:**
>
> When I wrote this code, only God and AI knew how it worked. 🙏
> Now, only God knows! 😇
>
> So, if you are trying to optimize this routing and it fails (most surely), please increase this counter as a warning for the next person:
>
> `total_tokens_wasted_here = 2Billion`

Android → Mac screen mirroring. Phone screen cast to Mac window. View only. No WebRTC.

```
Android → Mac   (phone screen cast to Mac window)
```

LAN-only. Mutual-TLS. QR-only pairing. Raw H.264 over encrypted media transport. No cloud, no accounts, no STUN/TURN. The only internet request is a GitHub Releases update check, whose frequency you choose in Settings (at launch, once a day, once a week, once a month, silent, or never); it fails silently when offline.

---

## Features

- **Discovery:** Mac advertises `_mirroring._tcp` via Bonjour; Android finds it with `NsdManager`.
- **Pairing:** QR code only by default. Mac shows its certificate fingerprint + one-time token. Android scans and pins the fingerprint. 9-digit check-code (`SHA-256(token ‖ fingerprint)` grouped 3-3-3) is shown under the QR for visual confirmation. Manual check-code entry is also available (build flag `MIRRORING_ALLOW_MANUAL_PAIRING` on): type the 9-digit code shown on your Mac into the numpad on your phone. Manual entry skips certificate pinning — the check code match provides verification.
- **Signaling:** JSON over pinned-TLS WebSocket (`wss`). Mac is the server. No SDP/ICE/STUN/TURN.
- **Media (Android → Mac):** Raw H.264 NALs over media transport. `MRM1 <session_id> <token>\n` → `MRM1 OK\n` authorization before any frame. Single-use per-session media token, never logged.
- **Media (Mac → Android):** Planned for Phase 3 — not yet built. Would use ScreenCaptureKit + VideoToolbox on Mac, MediaCodec on Android.
- **Transport:** Wi-Fi uses mutual-TLS TCP on the LAN (`media_port` from `session_answer`). USB uses the adb reverse tunnel. UDP media transport option exists (U2a stage) with HKDF-SHA256 keys, 26-byte header, AES-128-GCM, replay window.
- **Video:** H.264 Constrained Baseline/Main, no B-frames, CBR, 1080p max @ 30 FPS, 4–8 Mbps. HEVC optional by negotiation.
- **Debug overlay:** FPS, bitrate, RTT on both sides.
- **Security:** Certificate pinning, Android Keystore / macOS Keychain identity, single-use tokens, pairing token expires in 60 s, max 5 failed attempts.

---

## Screenshots

Phone app screens (from `docs/archive/shots/`):

| Start sharing                                        | During sharing                                                 | Stopped                                          | End                                      |
| ---------------------------------------------------- | -------------------------------------------------------------- | ------------------------------------------------ | ---------------------------------------- |
| ![Start sharing](docs/archive/shots/phone-start.png) | ![During sharing](docs/archive/shots/phone-during-sharing.png) | ![Stopped](docs/archive/shots/phone-stopped.png) | ![End](docs/archive/shots/phone-end.png) |

---

## Stack

| Layer      | Android                              | macOS                       |
| ---------- | ------------------------------------ | --------------------------- |
| Language   | Kotlin                               | Swift                       |
| UI         | Jetpack Compose                      | SwiftUI                     |
| Capture    | MediaProjection + foreground service | ScreenCaptureKit            |
| Codec      | MediaCodec (H.264)                   | VideoToolbox (H.264/HEVC)   |
| Render     | SurfaceView/TextureView              | Metal                       |
| Signaling  | Pinned-TLS WebSocket client          | Pinned-TLS WebSocket server |
| Identity   | Android Keystore                     | macOS Keychain              |
| Min/target | minSdk 29, compile/targetSdk 36      | macOS 14+, Apple Silicon    |

---

## Protocol (version 3)

Messages: `device_announce`, `pair_request`, `pair_result`, `session_offer`, `session_answer`, `keyframe_request`, `session_started`, `session_stopped`, `connection_failed`.

Every message has `type`, `version`, `device_id`; session messages add `session_id`.

- `session_offer` — transport (`wifi`/`usb`), `media_port`, video/audio parameters, `security.ssrc`
- `session_answer` — `security.token` (single-use media token)

No SDP, ICE, STUN, or TURN.

Schema: `shared/protocol/signaling-schema.json`

---

## Build

```bash
# Clone
git clone https://github.com/sathish46-lab/TomBeam.git
cd TomBeam

# Build everything (Android APK + macOS app + DMG into ./dist)
./build.sh all

# Build only Android
./build.sh android

# Build only macOS
./build.sh mac
```

### Prerequisites

- **Android:** Android Studio + SDK (ANDROID_HOME), JDK 17 (`JAVA_HOME`)
- **macOS:** Xcode + `xcodegen` (`brew install xcodegen`)
- **Signing:** `build.sh` auto-generates a release keystore at `~/.mirroring-signing/` on first run. Override with `MIRROR_KEYSTORE`, `MIRROR_KS_PASS`, `MIRROR_KEY_ALIAS` env vars.

### Output

```
dist/
  Mirroring.apk          # signed release Android APK
  Mirroring-debug.apk    # debug build (with TestControlReceiver)
  Mirroring.app          # macOS app bundle
  Mirroring.dmg          # macOS disk image
```

---

## Install

**Android:**

```bash
adb install -r dist/Mirroring.apk
```

**macOS:**

```bash
cp -R dist/Mirroring.app /Applications/
xattr -cr /Applications/Mirroring.app   # clear quarantine
open /Applications/Mirroring.app
```

On first launch the Mac app creates its P-256 identity in the Keychain — you may see a Keychain access prompt. Enter your Mac password / click Allow.

---

## Project layout

```
apps/android/          # Gradle project, module 'app', applicationId com.mirroring.android
apps/macos/            # XcodeGen project, scheme/product 'Mirroring', bundle com.mirroring.macos
shared/protocol/       # signaling-schema.json (JSON Schema draft 2020-12)
docs/
  architecture.md      # system architecture
  design.md            # design tokens & screen specs
  plans/               # phase plans (phase1, phase2, udp)
  testing/             # test contract doc
  archive/             # auto-generated test reports & screenshots (gitignored)
build.sh               # root build script
AGENTS.md              # build instructions for coding agents
MODES.md               # connection modes & validation rules
TESTCONTRACT.md        # test contract for matrix.sh
```

---

## Phases

| Phase                                            | Status                  |
| ------------------------------------------------ | ----------------------- |
| 0. Docs, design, protocol, empty apps            | Done                    |
| 1. Discovery and pairing (QR only, TLS pinning)  | Done                    |
| 2. Android → Mac raw H.264 pipeline              | Done                    |
| 3. Mac → Android raw H.264 pipeline              | Planned — not yet built |
| 4. Reconnect, rotation, adaptive quality, polish | In progress             |

---

## Testing

- `./matrix.sh release|wifi|usb|both|quality|preflight|kill|soak` — integration test matrix (needs debug APK installed + Mac app running)
- `./stress.sh wifi 10` — 10-round Wi-Fi stress test
- Unit tests: `./gradlew testReleaseUnitTest` (Android), `xcodebuild test` (Mac)

---

## Security notes

- Pairing token is single-use, expires in 60 s; max 5 failed attempts.
- Media token is single-use per session; never logged.
- Media uses mutual-TLS; Android presents its Keystore client certificate, Mac verifies against paired fingerprint.
- No secrets, tokens, or keys are committed to the repository. Signing material lives at `~/.mirroring-signing/` (outside the repo).

---

## License

MIT License. See [LICENSE](LICENSE).
