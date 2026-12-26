# UDP media plan (U2a) — Android → Mac, Wi-Fi only; no code yet

## Decision note
AGENTS.md line 11 already says raw H.264 via MediaCodec (Android) / VideoToolbox (Mac) with "No WebRTC dependency" — it does NOT forbid that pipeline; it forbids WebRTC. AGENTS.md line 12 says Wi-Fi media is mutual-TLS TCP; line 32 says Media uses mutual-TLS TCP. MODES.md line 5 says "Wi-Fi media is mutual-TLS TCP ... not UDP/WebRTC" (S1 void). docs/architecture.md line 19 ("Media ... over mutual-TLS TCP on Wi-Fi"), line 43 ("TCP media framing (Wi-Fi)"), line 53 ("TCP ping/pong"), lines 120/128 ("sends ... over mutual-TLS TCP"), line 142 ("mutual-TLS TCP for Wi-Fi media"), line 150 ("mutual-TLS TCP media transport"), line 171 ("migration to the raw UDP pipeline ... pending") all need editing. I will not edit them; I only list them.

## DECISION (owner, final)
WebRTC is removed. Wi-Fi media = H.264 over encrypted UDP (MediaCodec Android, VideoToolbox Mac). USB media stays TCP over adb reverse (adb reverse cannot carry UDP). TcpMediaTransport stays for USB and optional Wi-Fi fallback. Protocol v3 stays; bump only if new schema fields are added (I will ask before adding any field not in signaling-schema.json).

## 1 Secret ownership
Mac generates a fresh random 32-byte secret per session, sends only in session_answer.security.media_secret_hex (schema already allows it; signing-schema.json line ~148/154). Never logged, never reused; new socket AND new secret on every reconnect (Wi-Fi off/on). Remove any read of offer.security for media; offer.security.ssrc stays for RTCP-like SSRC only.

## 2 Modes
User modes unchanged: Auto / Wi-Fi only / USB only. UDP is a media transport inside Wi-Fi. Do NOT add UDP to TransportMode or set_mode. Add debug-only `set_media udp|tcp|auto` in src/debug TestControlReceiver.kt, exported with android:permission="android.permission.DUMP" (debug build only). Add `media=<tcp|udp>` to Mac TESTSTATE line and Android `query`. Update TESTCONTRACT.md accordingly.

## 3 Negotiation (schema fields already present; ask before adding new)
session_offer lists supported media transports (transport enum already includes wifi/usb/udp; signaling-schema.json line 41). Mac picks one and replies session_answer with its media_port+host and media_secret_hex only when transport=udp. Before session_started, phone sends an authenticated UDP ping; needs authenticated pong within a few seconds, else falls back to TCP with a clear log/UI message. Exact messages: session_offer, session_answer, session_started; control/ping/pong stay on signaling TLS or media channel.

## 4 Loss handling
Reuse 26-byte UdpMediaHeader (UdpMediaHeader.kt): version, flags (KEY/LAST), frameId, packetIndex, packetCount, captureTimeUs, counter. Confirmed sufficient — has frame id, fragment index/count, timestamp, keyframe flag, counter. Fragment by H264Packetizer; one datagram per fragment. Drop incomplete frames (missing last fragment → discard whole frame, request IDR). Mac→phone keyframe_request path exists (keyframe_request message). Periodic keyframes (IDR interval 1–2 s already in encoder settings). Decoder waits for IDR after loss. Pacing <=1200 bytes/datagram. Socket buffer sizes: set SO_RCVBUF/SO_SNDBUF (datagram socket) — confirm DatagramSocket.setReceiveBufferSize/setSendBufferSize APIs exist (Android) and SO_RCVBUF on Mac (confirmed via Darwin socket opts).

## 5 Addresses
Answer host = local address of the TLS signaling connection (getpeername/getsockname on the TLS socket), not "first IPv4". Android binds its DatagramSocket to the Wi-Fi Network (bind to InetAddress of Wi-Fi interface, or use NetworkBinding). After Wi-Fi off/on or any reconnect: new DatagramSocket AND new secret.

## 6 Crypto
HKDF-SHA256 from 32-byte secret → AES-128 key + per-direction salt. Nonce = direction byte + 8-byte packet counter (never repeats). Header (26 bytes) as AAD. Replay window (128) already in UdpMediaTransport.swift. Cheap length/version checks before decrypt. Known-answer test vectors in ONE shared file (docs/udp-kat.json) used by both Kotlin and Swift tests.

## 7 Lifecycle
Close sockets/decoders only on the session executor, never inside callbacks (MODES.md rule 6, lines 15-17). Generation numbers ignore late callbacks.

## 8 Stages
U2a-1 negotiation + secret (Mac generates, answer carries it). U2a-2 Mac receive + reassembly + decoder (UdpMediaTransport.swift onDatagram → H264VideoDecoder). U2a-3 Android send + fragmentation + pacing (UdpMediaTransport.kt sendFrame). U2a-4 fallback + test hooks (set_media debug command, TCP fallback on ping failure). U2a-5 tests. Each stage compiles + passes tests before next.

## 9 Tests (commands)
Shared KAT vectors docs/udp-kat.json. Fragmentation/reassembly: reorder, duplicate, loss, late fragment, oversized datagram. Tamper/wrong-secret datagrams dropped; replay rejected; nonce never repeats. Loss injection 1%/5%/10% via test-only lossy socket wrapper (no sudo/pfctl), report measured recovery time. UDP blocked → TCP fallback. `./matrix.sh wifi 3` with media=udp required in state line; silent TCP fallback FAILs test. 10-minute soak. Mark anything not run NOT RUN.

## 10 Not in scope
Mac → Android UDP (U2b). Do not weaken mutual TLS, pinning or pairing. WebRTC removal is a later separate commit after matrix passes.

## 11 Protocol v2
Remove SDP/ice_candidate (already absent in v3). session_offer/answer carry codec profile/level, width, height, fps, bitrate cap, Mac UDP port+host, answer-only media secret. No new schema fields without asking me.

## 12 Stats without WebRTC
FPS from decoded frames; bitrate from received bytes; RTT from authenticated ping/pong. Real values only.

## 13 Removal order
Keep WebRTC compiled+default until UDP passes ./matrix.sh wifi 3, stress.sh wifi 10 (10/10), 10-min soak, loss-injection tests. Then one separate commit removes WebRTC code + both dependencies (libs.versions.toml, project.yml SPM package, pinned-versions tables); ./build.sh must still pass. Tag the last WebRTC commit first.

## 14 Fake-phone integration test (no WebRTC)
Fake phone sends pre-encoded H.264 frames through real UDP framing + crypto. Old scenarios surviving: preflight, Wi-Fi off/on recovery, mode matrix, quality, soak, kill tests. Scenarios dropped: anything requiring WebRTC objects or ICE.

Plan complete. Waiting for your go-ahead before writing code or editing AGENTS.md/MODES.md/architecture.md.