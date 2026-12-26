# Wi-Fi media transport: staged design (TCP now, UDP only if measurements justify it)

Read AGENTS.md, MODES.md, TESTCONTRACT.md first. Real phone and real Mac only.
USB keeps the TCP path (adb reverse carries TCP only, and a cable does not lose packets).
Wi-Fi gets a second, separate transport module behind the same transport interface.
Removing either module must not break the other.

## Facts the design rests on
- 16 Mbps is small for a healthy 5 GHz link. The risk is latency spikes from loss and
  jitter, not bandwidth.
- The phone's screen is about 1080p-class. Offer only resolutions up to the display's real
  size. A 4K choice appears only if the display's long edge is at least 3840 px. Never
  upscale to fake 4K.
- Keyframes are 5 to 10 times bigger than average frames. They cause most loss and delay.

## Stage U0: measure the link (before writing any transport)
On the real phone and Mac, record: Wi-Fi band and link speed (adb shell dumpsys wifi),
ping RTT and loss Mac to phone over 60 s, and RTT while a 16 Mbps stream runs. Write the
numbers to docs/link-measurements.md. If the band is 2.4 GHz or RTT is above 20 ms idle,
say so: no transport will fix that.

## Stage U1: make the TCP path low latency (do this before UDP)
- TCP_NODELAY on both sides; small SO_SNDBUF; bounded send queue.
- When the queue is full: drop the oldest frames, keep the newest, request a sync frame.
- Phone holds a Wi-Fi lock while sharing (WifiManager.createWifiLock). Check on the real
  device whether WIFI_MODE_FULL_LOW_LATENCY works while another app (a game) is in the
  foreground. If it does not, use the mode that does. Cite the API level.
- Adaptive bitrate: lower the bitrate when the send queue or RTT grows; raise slowly.
- Measure with the stopwatch-photo method at 1080p/6 Mbps and at the highest the link holds.
Decision gate: if U1 meets the latency target on the real link, stop here.

## Stage U2: UDP media transport (only if U1 is not enough)
Control, quality commands and acks stay on the existing mutual-TLS TCP connection.
Only video packets use UDP.

Security (UDP has no TLS, so do not invent a weak scheme):
- The Mac creates 32 random bytes per session and sends them in session_answer over the
  pinned mutual-TLS signaling. Both sides derive keys with HKDF-SHA256: one key and one
  4-byte salt per direction.
- Each packet is encrypted and authenticated with AES-128-GCM. Nonce = 4-byte salt plus
  8-byte packet counter. A counter value is never reused under one key.
- Receiver keeps a 64-packet replay window and drops anything old, duplicate or
  that fails authentication. The Mac accepts packets only from the address that sent the
  first valid packet. The key dies with the session. Never log keys.
- Android uses javax.crypto AES/GCM/NoPadding. Mac uses CryptoKit AES.GCM.

Packet format (payload 1200 bytes max, so header, payload and the 16-byte tag stay under
the 1472-byte UDP limit):
  version u8, flags u8 (key, last), frame_id u32, packet_index u16, packet_count u16,
  capture_time_us u64, counter u64 (also the nonce), then the ciphertext and tag.

Sender:
- Split each encoded frame into packets. Pace them: a token bucket at about 1.5 times the
  target bitrate, and never send a whole keyframe as one burst.
- Keep a ring of the last 300 to 500 ms of packets for retransmission.
- Request nothing from the encoder except: sync frame on demand, bitrate changes.

Receiver:
- Reassemble by frame_id. Hold a small jitter buffer (start at 2 frames, adapt between
  1 and 5). Deliver frames in order to VideoToolbox.
- Missing packet: send a NACK for the missing indexes (at most 2 tries per packet and only
  if time remains before the frame's deadline). Still incomplete at the deadline: drop the
  frame and send a keyframe request (at most one per 500 ms).
- Frames that arrive later than the newest decoded frame are dropped, never queued.

Congestion control:
- Receiver reports every 100 to 200 ms: packets received, loss fraction, delay trend.
- Sender lowers bitrate fast (about 15 to 25 percent) on loss above 2 percent or rising
  delay, and raises it slowly (about 5 percent per second) while clean. Bounded by the
  user's cap and by the chosen resolution.
- State clearly that this is a simple controller, not a copy of WebRTC's, and measure it.

Optional later (only if measurements show burst loss): one XOR parity packet per group of
N packets to repair a single loss.

## Selection and fallback
Wi-Fi transport setting: TCP (default), UDP (experimental). If UDP gets no valid packet
within 3 s, or loss stays above 10 percent for 5 s, fall back to TCP and tell the user.
USB always uses TCP.

## Tests (real devices, no fakes)
- Security, run against the real code: unencrypted packet refused, wrong key refused,
  replayed packet refused, reordered packets accepted, packets from another address refused.
- Unit tests: packetizer and reassembler (loss, reorder, duplicate), replay window, NACK
  logic, pacer rate, congestion controller steps.
- Real link: matrix.sh wifi 10, kill, and a 10 minute soak on each transport.
- Quality: stopwatch-photo latency (30 samples, report p50 and p90) for TCP and UDP at 1080p
  6 Mbps and at the highest rate that holds. Record frame drops and keyframe requests.
- Report numbers as measured. No target is promised before it is measured.

## Order of work
U0, then U1, then decide. U2 only after a written decision with the numbers.
Each stage: plan, implement, compile after each file, all tests, ./build.sh, real-device
test, update docs/testing/testing.md and matrix.sh, commit, stop.
