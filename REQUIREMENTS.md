# Requirements: Android to Mac, low latency, two modes

Read AGENTS.md, MODES.md, TESTCONTRACT.md, UDP_DESIGN.md first. This file wins where they
conflict. Real phone and real Mac only. No emulator, no fake phone, no test shortcuts in release.

## Scope
- Direction: Android to Mac only. View only. Remove or disable every Mac to Android path.
- Two separate transports behind one interface. Removing one must not break the other.
- A mode setting on the phone: Auto, Wi-Fi only, USB only. The Mac shows the active mode,
  taken from the real media connection (a loopback peer means usb, a LAN peer means wifi).

## Latency requirements (measured, never assumed)
Define end-to-end latency as the stopwatch-photo gap on moving content, 30 samples, p50 and p90.
Also record per stage so we know where time goes: phone encode time, send queue wait,
Mac receive to decode-done, decode-done to drawn.
Acceptance is relative and recorded: USB p50 and p90 must be lower than Wi-Fi p50 and p90 on the
same content, and both must be written to docs/latency-results.md. Goals to verify, not promises:
USB near 100 ms, Wi-Fi near 150 ms on a clean link.
Always test with moving content (a playing video). A still screen produces almost no frames.

## USB mode (build and test this first)
- Media: the existing mutual-TLS TCP path with the per-session token, over adb reverse to
  127.0.0.1, on a fixed port reversed next to the signaling port. A cable loses no packets, so TCP
  is correct here. No UDP on USB.
- Test BEFORE changing anything: cable in, phone Wi-Fi off, share with a playing video, and show the
  picture on the Mac with TESTSTATE mode=usb and fps above 20. Report the real result first.
- Tuning for lowest delay (verify each API in the Android SDK or the Apple headers and cite it):
  MediaCodec: low-latency (API 30, guard for minSdk 29), realtime priority, high operating rate,
  no B-frames, surface to surface, bitrate and keyframe interval chosen for LAN-free USB (start
  1080p, 60 fps, 20 Mbps), keyframes only on demand.
  Mac: VideoToolbox real-time decode, no reorder buffer, draw each frame immediately with no
  presentation delay.
  Sender: bounded queue; when full drop old frames, discard non-key frames until a keyframe,
  request one at once.
- Show USB only as enabled when the reverse tunnel is active. Clear messages when the cable is
  out or USB debugging is off.

## Wi-Fi mode: UDP with TCP fallback
- Build UDP_DESIGN.md Stage U2 in sub-stages. Control and quality commands stay on mutual-TLS TCP.
  Video uses encrypted UDP (AES-128-GCM, per-direction keys from HKDF, header as AAD, replay window).
- Required: pacing, frame reassembly, small adaptive jitter buffer, deadline-based frame drop,
  NACK on the UDP return path, keyframe request on loss, congestion control with
  MediaCodec.setParameters, and a fallback to TCP when UDP fails. Decide on FEC from measured loss.
- Context: the user's modem is 2.4 GHz only and showed about 6 percent loss while sharing. Measure
  loss and delay each time and record them next to the latency result.

## Quality (phone and Mac, applies live)
Presets Smooth, Balanced, Sharp. Resolution only up to the phone display's real size. FPS 30 and 60.
Bitrate range per mode. Bitrate changes use MediaCodec.setParameters. Resolution and FPS changes use
the encoder and VirtualDisplay swap with no new consent. Show only phone-confirmed values.

## Security (unchanged, never weakened)
Pairing by QR, pinned mutual TLS, per-session token on every media connection, loopback ports
refuse plain TCP and unknown certificates. Never log keys or tokens.

## Acceptance tests (matrix.sh groups; real results only)
usb_only (phone Wi-Fi off), both_prefers_usb, wifi_only (UDP and TCP), loopback security refusals,
wifi recovery 10 of 10, kill tests, 10 minute soak with a game running (also record
adb shell dumpsys meminfo com.mirroring.android), quality changes live, latency table.

## Order of work
1. USB real test, then minimal fixes. 2. USB tuning and its latency numbers.
3. Mode selector and pre-share connection check. 4. UDP sub-stages with a latency comparison
after each. 5. Quality controls on the final transports.
Each step: plan, implement, compile after each file, all tests, ./build.sh, real-device test,
update docs, commit, stop. Never mark PASS without evidence.
