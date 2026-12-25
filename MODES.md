# Mirroring: connection modes, quality, validation and stability

Read AGENTS.md first. This file adds to it. Where they differ, this file wins.

**Current phase (S1):** Wi-Fi media is mutual-TLS TCP with a per-session token (protocol v3), not UDP/WebRTC. Sections below that mention ICE, STUN/TURN, `RtpSender`, UDP datagrams, or USB-only media streaming are void for S1 and must be re-implemented/re-validated in Phase 4+.

## How to work (these rules matter more than the features)
1. Analyse before you change. Read the code, then write a short plan with files.
2. One phase at a time. Finish it, run the checks, commit, then stop and report.
3. Never use an API without confirming it exists in the pinned library or SDK
   (cite the header or class). No guessing, no stubs presented as working.
4. Compile after every file. Run all unit tests and ./build.sh before you report.
5. Measure, don't claim. A test passes only if you ran it and saw the result.
   Anything not run is marked NOT RUN. Never mark PASS from a build alone.
6. No crashes. Native WebRTC objects are only closed or disposed on the one
   session executor, never inside an observer callback. Use generation numbers
   so late callbacks are ignored.
7. Never weaken security to make something work (mutual TLS, pinning, pairing).
8. Don't commit build output (build/, .build/, *.jar, dist/).

## Phase 0: gate (do first)
a) Wi-Fi recovery: after Wi-Fi off then on, frames must rise again by themselves.
   Find the real cause (dead signaling socket, stale Mac address, no new ICE
   gathering, no keyframe). Phone drives recovery. Fix it.
b) Pairing is QR-only with certificate pinning; the 9-digit check code is visual confirmation only and is not a pairing path.
c) Pass ./stress.sh wifi 10 with 10/10 rounds (frames return, 0 crashes).
Do not start Phase 1 until this passes.

## Phase 1: connection mode (one control, three choices)
Setting on the phone (stored locally), shown read-only on the Mac:
- Auto (default): use USB when the cable link is healthy, else Wi-Fi.
- Wi-Fi only: never use the USB tunnel, never connect to 127.0.0.1.
- USB only: never use Wi-Fi. Works with phone Wi-Fi off.
Rules:
- Wi-Fi mode and USB mode are separate modules behind one transport interface.
  Removing one must not break the other. They share capture, UI and pairing only.
- If both links are up, the chosen mode decides. Auto prefers USB.
- USB-only media is not implemented in S1. Show USB only as disabled with the text "USB setup" until a separate USB media module passes real-device tests. Do not pretend WebRTC or UDP media travels over the signaling tunnel.
- Show the active mode on both apps ("Wi-Fi" or "USB").
- Switching mode while sharing stops the session cleanly, then starts the new one.

## Phase 2: validate before sharing (phone)
"Paired" is not "connected". Add a preflight before "Start sharing":
1. Selected mode decides what to check:
   Wi-Fi: Mac found by discovery AND a quick authenticated hello over TLS (2 s).
   USB: adb tunnel reachable AND a quick authenticated hello.
2. The status line shows one of: Connected, Paired but offline, Mac app not
   running, USB cable not detected, USB debugging off, Wi-Fi not connected.
3. "Start sharing" stays disabled unless the status is Connected. Tapping a
   disabled button shows a toast or snackbar with the exact reason and a fix.
4. Only after preflight passes, show the system screen-capture consent.
5. If the link drops while sharing, stop capture cleanly and show a message.
The same check runs again at the moment of tapping, not only on screen open.

## Phase 3: quality (resolution, FPS, bitrate)
Selectable from the phone, and from the Mac window as a request the phone applies.
- Resolution list built from the real capture size: only values up to the phone's
  native size (for example 480p, 720p, 1080p, native). Never offer a size the
  screen cannot produce. A 4K option appears only if the display is 4K.
- FPS: 15, 30, 60 (60 only if the encoder and link keep up).
- Quality presets: Low latency, Balanced, Best quality, mapping to bitrate caps.
- Apply instantly without restarting where the codec supports it; otherwise require a restart and say so in the UI. Do not reference WebRTC/RtpSender.
- Show the actual resolution, fps, bitrate and RTT in the overlay (real stats).

## Phase 4: latency
List every latency setting you use and why. Check for: no B-frames, short key
frame interval, small receive jitter buffer, hardware codecs, frame dropping
instead of queueing, capture at native size then scale. Add a debug number for
capture-to-render delay. Report measured latency with the stopwatch-photo method
in docs. Do not state a number you did not measure.

## Phase 5 and later
Audio, then USB media, one at a time, only after Phases 0 to 4 are stable.

## Required tests (write results to docs/live-test.md, real results only)
- tools/stress.sh wifi 10: 10/10 pass.
- Mode matrix: Auto, Wi-Fi only, USB only, each with cable in and out.
- Preflight: Mac app closed, Wi-Fi off, cable out, USB debugging off: each shows
  the right message and blocks sharing.
- Quality: change resolution and FPS while sharing; picture keeps flowing.
- Soak: 10 minutes sharing, 0 crashes, fps stays above 0.
- Rotate, lock and unlock the phone, Stop from each side, kill each app.
