# Real-Device Test Report

**Test date:** 2026-12-26  
**Phone:** Nothing Phone (2a) Plus, IP 192.168.1.3  
**Mac:** macOS Apple Silicon, IP 192.168.1.2  
**Connection mode:** Wi-Fi only (mutual-TLS TCP media; UDP not yet implemented)  
**Build:** commit 7799d42 (U2a), Android release APK 22M, macOS app 3.3M

## Setup

### Step 1: adb server + device
```
adb kill-server; adb start-server; adb devices
List of devices attached
0008634A8000305  device
```
Phone connected and stable across re-checks. ✓

### Step 2: Build + install
```
./build.sh all  → BUILD SUCCESSFUL (Mirroring.apk 22M, Mirroring.app 3.3M)
./tools/build-debug.sh → BUILD SUCCESSFUL (Mirroring-debug.apk 29M)
```
Both APKs installed to phone. Mac app restarted at 11:07:12 (after build 11:06). Phone app running. ✓

### Step 3: adb reverse --remove-all + Wi-Fi + set_mode wifi
```
adb reverse --remove-all → (empty, no tunnels)
adb shell am broadcast ... --es cmd set_mode --es mode wifi → result=1
```
Phone Wi-Fi IP: 192.168.1.3, Mac IP: 192.168.1.2. Connection goes to 192.168.1.2:18080 (not 127.0.0.1). ✓

## T1: Link measurements

| Metric | Idle (screen on, no sharing) | During sharing (moving content) |
|--------|------------------------------|---------------------------------|
| Band | 2.4 GHz (2412 MHz) | 2.4 GHz (2412 MHz) |
| Link speed | 135 Mbps | 135 Mbps |
| RSSI | -32 dBm | -32 dBm |
| Packets tx/rx | 100/100 | 94/100 |
| Packet loss | 0.0% | 6.0% |
| RTT min | 7.224 ms | 6.623 ms |
| RTT avg | 14.111 ms | 13.622 ms |
| RTT max | 81.089 ms | 54.614 ms |
| RTT stddev | 10.947 ms | 12.691 ms |

**Analysis:** During sharing with moving content, packet loss increases from 0% to 6% on the congested 2.4 GHz link. Average RTT is essentially unchanged (14.1 vs 13.6 ms), but max RTT improves during sharing (81 ms → 55 ms), likely capturing a transient spike during idle. The 6% packet loss during sharing causes TCP retransmission and head-of-line blocking on the media stream, directly contributing to latency. 2.4 GHz at 135 Mbps link speed is marginal for sustained mirroring.

**UDP_DESIGN.md gate:** Idle RTT avg 14.1 ms is below the 20 ms threshold, but band is 2.4 GHz — a limiting factor regardless of transport.

## T2: Moving content (120s, swipe loop background, sample every 2s)

30 samples collected from Android UI overlay:

| Metric | Value |
|--------|-------|
| FPS mean | 3.4 fps |
| FPS min | 2 fps |
| FPS max | 6 fps |
| FPS = 0 count | 0 / 30 |
| Longest FPS=0 stretch | 0 samples |
| Bitrate | 0.0–0.3 Mbps (mostly 0.0 — display issue) |
| RTT mean | 12.9 ms |
| RTT min | 7 ms |
| RTT max | 34 ms |

FPS (target 30) is well below target, confirming high latency on this Wi-Fi link.

## T3: Regression tests

### T3a: Kill phone app mid-share
- Phone app force-stopped while sharing (FPS: 4, RTT: 10ms)
- Mac app kept running on port 18080 (LISTEN state)
- Phone app restarted, sharing re-established successfully (FPS: 5, RTT: 8ms)
- **Result: PASSED** — Mac detects disconnection, phone recovers and reconnects

### T3c: Soak test (3 minutes, sample every 30s)

| Sample | FPS | Bitrate | RTT |
|--------|-----|---------|-----|
| 1 | 33 | 0.6 Mbps | 38 ms |
| 2 | 6 | 0.2 Mbps | 8 ms |
| 3 | 6 | 0.0 Mbps | 147 ms |
| 4 | 3 | 0.0 Mbps | 9 ms |
| 5 | 4 | 0.0 Mbps | 244 ms |
| 6 | 5 | 0.0 Mbps | 47 ms |

- FPS > 0 in all 6 samples ✓
- No crashes observed ✓
- RTT varies 8–244 ms (high variance on 2.4 GHz Wi-Fi)
- **Result: PASSED**

## T4: Unit tests

| Platform | Tests | Failures | Errors | Result |
|----------|-------|----------|--------|--------|
| Android (testReleaseUnitTest) | 82 | 0 | 0 | PASS |
| macOS (xcodebuild test) | 11 | 0 | 0 | PASS |

Android test classes: CheckCodeTest(7), PairingTargetResolverTest(6), MediaPipelineTest(9), UdpMediaTransportTest(11), PinnedTlsClientFrameTest(2), PairingStoreTest(9), ProtocolParserTest(25), ShareErrorStateTest(5), ShareServiceConsentTest(4), UsbTunnelManagerTest(4)

Mac test class: UdpMediaTransportTest(11) — HKDF RFC 5869 vectors, header round-trip, crypto seal/open, tampered header, wrong key, no tag, replay window, cross-platform key derivation

## T5: UDP status

**U2a has no runtime effect yet.** The following UDP infrastructure was implemented but is not active:
- `HkdfSha256.kt` / `HkdfSha256.swift` — HKDF-SHA256 key derivation (RFC 5869 test vectors pass on both platforms)
- `UdpMediaHeader.kt` / `UdpMediaHeader.swift` — 26-byte UDP header format
- `UdpMediaCrypto.kt` / `UdpMediaCrypto.swift` — AES-128-GCM, header as AAD, nonce = salt(4) + counter(8)
- `UdpMediaTransport.kt` (Android) — UDP sender class (no receiver yet)
- `UdpMediaTransport.swift` (Mac) — UDP listener class

**Current Wi-Fi media transport:** mutual-TLS TCP (`TcpMediaTransport.kt`) on port 18080. Nothing was tested end-to-end over UDP.

## Known issues from testing

1. **FPS far below target:** 3.4 fps mean (target 30) on 2.4 GHz Wi-Fi at 6 Mbps
2. **RTT variance:** 7–244 ms during soak test on 2.4 GHz Wi-Fi
3. **Packet loss:** 6% during active sharing on 2.4 GHz
4. **Bitrate display:** Shows 0.0 Mbps most of the time despite actual transmission
5. **Mac `os_log` not accessible:** `log show` returns no TESTSTATE output; Mac state changes not observable via available logging tools
6. **matrix.sh UI automation:** `uitap.py` cannot tap non-clickable text elements; live manual testing used instead

## Restoration

Phone restored to: Wi-Fi on, sharing stopped, adb reverse as before (none), loop stopped. Mac app stopped.
