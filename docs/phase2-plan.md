# Phase 2 Plan: Android → Mac Screen Casting

## Status: Implementation

## Scope
Direction 1: Android phone captures its screen → Mac displays the video. View only. One direction at a time.

## Protocol (shared/protocol/signaling-schema.json)
Already contains all session message types:
- `session_offer` / `session_answer` — SDP with `direction: "android_to_mac"`
- `ice_candidate` — candidate, sdpMid, sdpMLineIndex
- `session_started` — session active
- `session_stopped` — reason enum (user_stopped, capture_stopped, permission_revoked, peer_disconnected, connection_lost, error)
- `connection_failed` — code + plain-language message

Envelope rules: type, version, device_id, session_id. Unknown types and extra fields rejected.

## Signaling Flow (Phone → Mac)
1. Phone connects over `wss` to paired Mac using TLS with pinned server fingerprint + client cert
2. Phone sends `device_announce`, then `session_offer` (SDP + direction=`android_to_mac`)
3. Mac replies with `session_answer` (SDP)
4. Both sides exchange `ice_candidate` messages
5. Both sides send `session_started`
6. Video flows
7. Either side sends `session_stopped` (reason) to tear down

## Android State Machine
```
Empty --(Home → select Mac → Start sharing)--> Loading (MediaProjection consent)
Loading --(user grants)--> Connected (capture starts, offer sent)
Loading --(denied)--> Error (denied consent)
Connected --(user Stop)--> Empty
Connected --(system ends capture)--> Empty
Connected --(session_stopped from Mac)--> Empty
Connected --(network lost)--> Error
```

## Mac State Machine
```
Empty --(phone session_offer)--> Connected (answer sent, ICE exchanged)
Connected --(phone session_stopped)--> Empty
Connected --(user Stop)--> Empty (send session_stopped)
Connected --(network lost)--> Error
```

## Android Implementation Details

### Permissions (AndroidManifest.xml)
- `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIA_PROJECTION`, `MEDIA_PROJECTION`
- `CAMERA`, `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`, `WAKE_LOCK`
- `CAPTURE_VIDEO_OUTPUT` (Android 14+ requirement)

### ShareService.kt (Foreground service)
- Type: `mediaProjection`
- Persistent notification with Stop action
- `onStartCommand`: starts `ShareService` → `ShareSession.start()`
- `onStartCommand` ACTION_STOP: stops `ShareService`, `stopForeground(true)`, `stopSelf()`

### ShareSession.kt (Session management)
- Creates `PeerConnectionFactory` with `HardwareVideoEncoderFactory` + `DefaultVideoDecoderFactory`
- Creates `PeerConnection` with `RTCConfiguration()` (empty ICE servers - LAN only)
- Creates `VideoSource` (screencast=true), `VideoTrack`, adds to `MediaStream`, adds to `PeerConnection`
- Creates `MediaProjectionVideoCapturer` with result code/data from system consent
- Sends `session_offer` with SDP
- Handles `session_answer`, `ice_candidate`, `session_started`, `session_stopped`, `connection_failed`
- `unpair()`: closes peer connection, stops capturer, stops foreground service, removes notification

### MediaProjectionVideoCapturer.kt
- Uses `ImageReader` with `YUV_420_888` format
- Converts to `I420Buffer` via `JavaI420Buffer.allocate()`
- Caps at 1280×720, 30 FPS

## Mac Implementation Details

### TLSServer.swift
- Accepts `session_offer`, `ice_candidate` from paired clients only (fingerprint check)
- Delegates to `PairingViewModel`

### PairingViewModel.swift
- `didReceiveSessionMessage` delegates to `MirroringSessionHandler`

### MirroringSessionHandler.swift (in MirroringApp.swift)
- Creates `MirroringSessionReceiver` on first `session_offer`
- Forwards `onAnswer` / `onIceCandidate` callbacks to `TLSServer.broadcast()`
- Tracks `isReceiving` state

### MirroringSessionReceiver.swift
- Creates `RTCPeerConnectionFactory` with `RTCDefaultVideoEncoderFactory` + `RTCDefaultVideoDecoderFactory`
- Creates `RTCPeerConnection` with `RTCConfiguration()` (empty ICE servers)
- `setRemoteDescription(offer)`, `createAnswer()`, `setLocalDescription(answer)`
- Receives ICE candidates via `addIceCandidate()`
- `didAdd stream` → adds video track to `RTCMTLNSVideoView`
- `didChange connectionState` → stops on `.failed`/`.disconnected`/`.closed`

### MirroringWindowView.swift
- `RTCMTLNSVideoView` renders remote video
- Aspect-ratio lock via `WindowAspectRatioLock`
- Controls: Stop, Fit, Stats (currently disabled with "Available in Phase 2/3")

## Teardown Triggers
| Trigger | Action |
|---------|--------|
| User taps Stop (phone or Mac) | Send `session_stopped(reason=user_stopped)`, tear down |
| System ends capture (screen lock, another projection) | `MediaProjectionCallback.onStop()` → `session_stopped(reason=capture_stopped)` |
| Network lost | WebSocket close → `session_stopped(reason=connection_lost)` |
| WebRTC failure | `session_stopped(reason=error)` |
| Second session attempt while active | `connection_failed(code=session_busy)` |

## Testing Plan
1. `./build.sh` passes (Android APK + macOS app + DMG)
2. Android unit tests: `testReleaseUnitTest` (26 tests)
3. Mac unit tests: `xcodebuild test` (23 tests)
4. Real-device pairing test on same Wi-Fi
5. Real-device video test: phone shares screen, Mac displays in window
6. Stop from both sides
7. Network drop mid-session
8. 10-minute soak test with FPS/bitrate/RTT measurements
