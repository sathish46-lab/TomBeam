# Phase 1 plan: Bonjour discovery and QR-only pairing

**Do not write implementation code yet.** This is a plan only. Implementation is Phase 1 after Phase 0/build verification is complete.

## Scope

Implement discovery and QR-only pairing on both Mac and Android. No video capture, WebRTC session, MediaProjection, ScreenCaptureKit, foreground service, or persistent notification in Phase 1.

In scope:
- Mac advertises `_mirroring._tcp` on the LAN with the WebSocket/TLS signaling port. Include `mac_device_id` in the Bonjour TXT record so Android connects to the Mac named in the QR.
- Android discovers the Mac with `NsdManager` on the same Wi-Fi network.
- Pinned `wss://` signaling from Android to Mac; Mac is the server. Mutual TLS is required, not optional.
- Device keys and self-signed device certificates created on first launch; stored in macOS Keychain / Android Keystore.
- Mac shows QR code containing its certificate SHA-256 fingerprint and a one-time pairing token.
- Android scans the QR, sends `pair_request`, Mac returns `pair_result`.
- Single-use token: expires after 60 s; max 5 failed attempts; lockout until a new code is generated.
- Paired-device records (device ID, name, platform, certificate fingerprint); unpair removes a record and blocks reconnection until re-pair.
- Unit tests for protocol parsing and pairing logic on both platforms.
- Manual two-device test on the same Wi-Fi.

Out of scope for Phase 1: video, WebRTC, capture permissions, STUN/TURN, cloud/accounts, reconnect logic, adaptive quality.

## Current state

- Phase 0 build passes (`./build.sh` produces APK, macOS app, DMG).
- Android and Mac UI shells exist with honest Empty states.
- Pair/Mirroring primary actions are disabled with “Available in Phase 1/2/3” notices.
- `shared/protocol/signaling-schema.json` defines the v1 envelope and message types.

## Network and discovery

### Mac advertiser
- Advertise `_mirroring._tcp` on the LAN (not localhost) with Bonjour.
- Include `mac_device_id` and the signaling WebSocket port in the Bonjour TXT record.
- `Info.plist`: `NSLocalNetworkUsageDescription`, `NSBonjourServices = ["_mirroring._tcp"]`.
- Handle denied local network access with a plain-language message and a button to System Settings (macOS network permission is usually prompted automatically; do not fake a granted state).

### Android discoverer
- `NsdManager` discovers `_mirroring._tcp` on the same Wi-Fi.
- Manifest: `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`, `CAMERA` (camera only for QR scanning).
- Discover within 10 s; if not found, show plain-language help: check Wi-Fi, same network, no VPN/firewall, Mac discoverability.
- Do not cache or present fake discovered devices.

## Signaling

- Transport: JSON text messages over WebSocket `wss://`; Mac is server; Android is client.
- Port comes from Bonjour discovery, not hardcoded.
- Every message: `type`, `version`, `device_id`. Session messages add `session_id`. Pair messages do not require `session_id`.
- Phase 1 types used: `pair_request`, `pair_result`. Other types are parsed/validated but not acted on.
- Schema violations: unknown `type`, wrong `version`, missing `device_id`, extra fields => protocol error; close WebSocket and return `pair_result`/connection failure where applicable.
- Mutual TLS is required. The Mac presents a self-signed server certificate; Android pins that server certificate SHA-256 fingerprint from the pairing QR and refuses mismatches. The Mac also requires the phone's client certificate fingerprint from the TLS handshake, never from JSON.
- Before pairing, an unknown client certificate may only send `pair_request` carrying a valid single-use token. After pairing, the Mac accepts subsequent connections only from paired client certificate fingerprints; unpaired certificates are rejected at the TLS layer.

## Device certificates and trust model

### Key creation and storage
- On first launch, each app creates a device key pair and self-signed device certificate.
- macOS: Keychain, non-exportable where possible, access controlled by the app.
- Android: Android Keystore, non-exportable private key where possible, bound to the app.
- Never log, print, or export private keys or pairing tokens.

### Identities
- `device_id`: stable per-install identifier derived from device key/certificate.
- Certificate fingerprint: SHA-256 of the device certificate DER/SPKI, formatted for QR and logs only as grouped hex.
- Paired-device record: device ID, display name, platform, certificate fingerprint, paired-at time.

### QR payload
- `qr_pairing_payload`: `v`, `mac_device_id`, `fingerprint_sha256`, `token`, `expires_at`.
- QR encodes the Mac’s certificate fingerprint and one-time token only. No PIN fallback.
- Token is random, single-use, expires after 60 s. Only the Mac's clock decides expiry.
- Name and pin the QR generation library used by the Mac and the QR scanning library used by Android; record the exact pinned versions.

### How the Mac verifies the phone
1. Phone connects over `wss` to the discovered Mac. Android pins the Mac's server certificate fingerprint from the pairing QR; the Mac verifies the phone's client certificate fingerprint from the TLS handshake, never from JSON.
2. Before pairing, an unknown client certificate may only send `pair_request` carrying a valid single-use token; the Mac rejects any other message from an unknown certificate.
3. Mac looks up the token. Reject if missing, expired, already used, unknown, or if the attempt limit is reached. Only the Mac's clock decides token expiry.
4. On valid token, Mac records/updates the paired-device record using the phone's `device_id` and the client certificate fingerprint from the TLS handshake.
5. `pair_result` accepts or rejects with reason: `invalid_token`, `expired_token`, `too_many_attempts`, or `invalid_code`/generic failure.
6. After pairing, subsequent connections are accepted only from paired client certificate fingerprints; unpaired certificates are rejected at the TLS layer.

### Lockout
Lock on the 5th failed pairing attempt. Reject all pairing attempts until a new QR/token is generated.

## Pairing state machine

Mac `MacPairUiState`: `empty`, `loading`, `active(PairingCode)`, `error(MacPairErrorKind)`, `connected`.
Android `PairUiState`: `Empty`, `Loading`, `Error(kind)`, `Connected(macName)`.

Transitions:
- `empty` --user generates code--> `loading` --cert/token ready--> `active(code, expires_at)`.
- `active` --scan/token valid and within limit--> `connected`.
- `active` --token invalid/expired/unknown--> `error`, increment failure count.
- `active` --5 failures--> `locked` error until new code.
- `active` --user requests new code--> `loading` then new `active`.
- `connected` --user taps Done--> back to Devices/Home with paired-device record visible.
- `connected` --unpair--> remove the paired-device record, close any open WebSocket connection, and reject future connections until re-pair.

Pairing UI shows only real data. Active QR state renders `PairingCode(payload, expiresAt)` with countdown and “New code”. No fake QR, fingerprint, or token in the running app.

## Permissions

- Camera: Android requests `CAMERA` only when QR scanning starts. Denied => `Camera access is off` error with Open Settings.
- Local network: Mac shows denied state with button to System Settings; Android uses normal network permissions and platform-local-network behavior.
- Screen Recording: not used in Phase 1; keep the Settings permission row informational.
- No Microphone/Contacts/Location unless required by the platform for Wi-Fi scanning; do not request unnecessary permissions.

## Error cases

| Case | Sender | Response / behavior |
|---|---|---|
| Unknown/invalid JSON message | Mac/Android | Protocol error; close WebSocket |
| Wrong `version` / missing `device_id` | Mac/Android | Reject/close |
| Unknown `type` | Mac/Android | Protocol error |
| Token not found | Mac | `pair_result` rejection, reason `invalid_token` |
| Token expired | Mac | `pair_result` rejection, reason `expired_token` |
| Token already used | Mac | `pair_result` rejection, reason `invalid_token` or `expired_token` |
| >5 failed attempts | Mac | Lockout; reject until new code/token generated |
| Certificate pin mismatch | Android | Refuse TLS connection; no `pair_result` over unsafe channel |
| Pairing canceled by user | Either | Return to empty/idle; no partial paired record |
| Network lost during pairing | Either | Clear in-flight pairing state; show retry/help |
| Unpair | Either | Remove paired-device record and close any open connection; require re-pair to reconnect |
| Unpaired device reconnects after pairing | Mac | Reject connection at the TLS layer; require re-pair |

## Unit tests

Platforms:
- Android: Kotlin/JVM unit tests run by `testDebugUnitTest`/`testReleaseUnitTest` in `apps/android/app/src/test/...`.
- macOS: Swift tests through a test target added to `apps/macos/project.yml` once parsing/pairing exists.

Test cases:
- Envelope validation: missing/extra `type`, `version`, `device_id`; wrong version; extra fields rejected.
- Session-message validation: `session_id` present where required.
- QR payload parse: valid `v`, `mac_device_id`, `fingerprint_sha256`, `token`, `expires_at`; reject malformed/expired/missing fields.
- Token lifecycle: generation, single-use consumption, 60 s expiry, reuse rejection.
- Attempt counter: increment on failures; lockout at 5; reset on new code.
- Certificate fingerprint: SHA-256 formatting and comparison; case-insensitive hex compare.
- `pair_request` validation: token present, device ID present, fingerprint present.
- `pair_result` reasons: `invalid_token`, `expired_token`, `too_many_attempts`, accept.
- TLS pin mismatch: reject mismatched server certificate fingerprint.
- No secrets in test output/logs.
- Copied phone fingerprint presented with a different phone key is rejected.
- Wrong Mac server certificate is rejected by Android pin validation.

Run: `./build.sh` runs Android `testReleaseUnitTest`. Do not change `build.sh`. Run Swift unit tests with a separate `xcodebuild test -project apps/macos/Mirroring.xcodeproj -scheme Mirroring` command when tests exist; document that command here after it is added.

## Manual two-device test (same Wi-Fi)

1. Connect Mac and Android phone to the same Wi-Fi; disable VPN and firewall blocking.
2. On Mac, open Mirroring › Pair. Confirm Mac shows QR with certificate fingerprint, one-time token, and “Expires in 60 s” countdown.
3. On Android, open Mirroring. Confirm it lists/finds the Mac within 10 s or shows help if not found.
4. Android scans the Mac QR. Confirm `pair_result` success, phone shows “Paired with `<Mac name>`”, and Mac shows “Phone paired”.
5. Android Home lists the paired Mac. Mac Settings › Paired devices shows the phone.
6. Expired-code test: wait >60 s or manipulate expiry; scan again; expect `That code expired` / `expired_token`.
7. Reuse-test: scan the same used QR again; expect rejection / `invalid_token`.
8. Lockout test: fail pairing 5 times with bad tokens; expect lockout until a new code is generated.
9. Unpair test: remove the device from either Settings; reconnection is rejected until a new pair is completed.
10. Wrong-cert test: do not use with a different Mac/QR; Android pin mismatch must refuse connection.
11. Confirm no crashes in logcat and no tokens/keys logged.

## Definition of done

- `./build.sh` passes.
- Pairing state machines and UI states exist and compile.
- Unit tests pass for protocol parsing and pairing logic.
- Two-device manual test passes on the same Wi-Fi.
- No fake devices, QR payloads, or paired records at runtime.
- `docs/testing/testing.md` updated with actual PASS/FAIL/NOT RUN results; nothing marked PASS unless run.
