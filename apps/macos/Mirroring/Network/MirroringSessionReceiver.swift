import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import os

/// Handles one incoming Android -> Mac raw-media session over TCP or UDP.
/// Owns the media receiver, VideoToolbox decoder and frame delivery to the Metal sink.
final class MirroringSessionReceiver {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")

    private let queue = DispatchQueue(label: "com.mirroring.macos.receiver")
    private let queueKey = DispatchSpecificKey<Void>()
    private let statsLock = NSLock()
    private let sinkLock = NSLock()

    private var media: TcpMediaReceiver?
    private var udpTransport: UdpMediaTransport?
    private var decoder: H264VideoDecoder?
    private var audioPlayer: AudioPlaybackEngine?
    private var videoSink: VideoSink?
    private var lastReportedSize: CGSize = .zero
    private var sessionId: String?
    private var peerFingerprint: String?
    private var remoteSsrc: UInt32 = 0

    /// Pending UDP fragments awaiting reassembly: frameId -> [packetIndex: payload]
    private var pendingUdpFrames: [UInt32: [Int: [UInt8]]] = [:]

    private var statsTimer: DispatchSourceTimer?
    private var totalBytes: Int64 = 0
    private var framesDecoded: Int64 = 0
    private var framesReceived: Int64 = 0
    private var lastBytes: Int64 = 0
    private var lastFrames: Int64 = 0
    private var lastStatsTimeMs: Int64 = 0
    private var lastRttMs: Int = 0
    private var lastKeyframeReceivedMs: Int64 = 0

    private var stopped = false
    private var lastKeyframeRequestMs: Int64 = 0

    var onAnswer: ((SessionAnswer) -> Void)?
    var onKeyframeRequest: ((KeyframeRequest) -> Void)?
    var onStats: ((Int, Double, Int, Int) -> Void)?
    var onDecodedFrame: ((CGSize) -> Void)?
    var onFrameDecoded: (() -> Void)?
    var onConnectionFailed: ((String, String, String) -> Void)?
    var onHeartbeat: (() -> Void)?
    var onMediaPeer: ((String) -> Void)?

    init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    func setVideoSink(_ sink: VideoSink?) {
        sinkLock.lock()
        videoSink = sink
        sinkLock.unlock()
    }

    private func enqueueToSink(_ imageBuffer: CVImageBuffer) {
        sinkLock.lock()
        let sink = videoSink
        sinkLock.unlock()
        sink?.enqueue(imageBuffer)
    }

    private func clearVideoSink() {
        sinkLock.lock()
        let sink = videoSink
        sinkLock.unlock()
        sink?.clear()
    }

    func start(offer: SessionOffer, remoteHost: String?, peerFingerprint: String) {
        queue.async { [weak self] in
            self?._start(offer: offer, remoteHost: remoteHost, peerFingerprint: peerFingerprint)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?._stop()
        }
    }

    func stopAndWait() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            _stop()
            return
        }
        queue.sync { _stop() }
    }

    private func _start(offer: SessionOffer, remoteHost: String?, peerFingerprint: String) {
        guard !stopped else { return }
        sessionId = offer.sessionId
        self.peerFingerprint = peerFingerprint
        remoteSsrc = offer.security.ssrc
        os_log("MirroringSessionReceiver: starting session=%{public}@ transport=%{public}@ remote=%{public}@",
               log: Self.log, type: .info, offer.sessionId, offer.transport, remoteHost ?? "unknown")

        if offer.transport == "udp" {
            _startUdp(offer: offer)
            return
        }

        let newMedia = TcpMediaReceiver(expectedPeerFingerprint: peerFingerprint)
        let newDecoder = H264VideoDecoder()
        let newAudio = AudioPlaybackEngine(audio: offer.audio)
        media = newMedia
        decoder = newDecoder
        audioPlayer = newAudio

        newMedia.onAnswer = { [weak self] answer in
            self?.onAnswer?(answer)
        }
        newMedia.onConnectionFailed = { [weak self] code, message in
            guard let self else { return }
            let session = self.sessionId ?? offer.sessionId
            os_log("MirroringSessionReceiver: media failed code=%{public}@ message=%{public}@",
                   log: Self.log, type: .error, code, message)
            self.onConnectionFailed?(session, code, message)
        }
        newMedia.onKeyframeRequest = { [weak self] request in
            self?.onKeyframeRequest?(request)
        }
        newMedia.onRttUpdated = { [weak self] rtt in
            guard let self else { return }
            self.statsLock.lock()
            self.lastRttMs = rtt
            self.statsLock.unlock()
        }
        newMedia.onHeartbeat = { [weak self] in
            self?.onHeartbeat?()
        }
        newMedia.onMediaPeer = { [weak self] host in
            self?.onMediaPeer?(host)
        }
        newMedia.onVideoBytes = { [weak self] byteCount in
            guard let self else { return }
            self.statsLock.lock()
            self.totalBytes += Int64(byteCount)
            self.statsLock.unlock()
        }
        newMedia.onVideoFrame = { [weak self] frame in
            guard let self else { return }
            self.statsLock.lock()
            self.framesReceived += 1
            if frame.keyframe {
                self.lastKeyframeReceivedMs = Self.nowMs()
            }
            self.statsLock.unlock()
            self.decoder?.decode(frame)
        }
        newMedia.onAudioConfig = { [weak newAudio] config in
            newAudio?.setConfig(config)
        }
        newMedia.onAudioFrame = { [weak newAudio] frame in
            newAudio?.enqueue(frame)
        }

        newDecoder.onDecodedFrame = { [weak self] sampleBuffer, size in
            guard let self else { return }
            self.statsLock.lock()
            self.framesDecoded += 1
            self.statsLock.unlock()
            // Hand the pixel buffer straight to the renderer. It coalesces to
            // the newest frame and dispatches only the display update to main.
            if let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                self.enqueueToSink(imageBuffer)
            }
            self.onFrameDecoded?()
            if size != self.lastReportedSize {
                self.lastReportedSize = size
                DispatchQueue.main.async { [weak self] in
                    self?.onDecodedFrame?(size)
                }
            }
        }
        newDecoder.onDecodeError = { [weak self] in
            self?.requestKeyframe(reason: "decode_error")
        }

        startStats()
        newMedia.start(offer: offer)
    }

    private func _startUdp(offer: SessionOffer) {
        os_log("MirroringSessionReceiver: UDP transport audio is not supported; continuing video only",
               log: Self.log, type: .info)
        // Generate a fresh 32-byte media secret for this session (never reused).
        let secretKey = SymmetricKey(size: .bits256)
        let secretBytes = Array(secretKey.withUnsafeBytes { Array($0) })
        let secretHex = secretBytes.map { String(format: "%02x", $0) }.joined()

        do {
            let crypto = try UdpMediaCrypto.derive(secret: secretBytes, info: "phone-to-Mac")
            let newUdp = try UdpMediaTransport(crypto: crypto)
            var decoder: H264VideoDecoder?
            decoder = H264VideoDecoder()

            decoder?.onDecodedFrame = { [weak self] sampleBuffer, size in
                guard let self else { return }
                self.statsLock.lock()
                self.framesDecoded += 1
                self.statsLock.unlock()
                if let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                    self.enqueueToSink(imageBuffer)
                }
                self.onFrameDecoded?()
                if size != self.lastReportedSize {
                    self.lastReportedSize = size
                    DispatchQueue.main.async { [weak self] in
                        self?.onDecodedFrame?(size)
                    }
                }
            }
            decoder?.onDecodeError = { [weak self] in
                self?.requestKeyframe(reason: "decode_error")
            }

            newUdp.onDatagram = { [weak self, weak decoder] headerBytes, payload in
                guard let self, let decoder else { return }
                do {
                    let header = try UdpMediaHeader.decode(headerBytes)
                    self.pendingUdpFrames[header.frameId, default: [:]][Int(header.packetIndex)] = payload
                    // Last fragment received: reassemble and decode.
                    if header.packetIndex == header.packetCount - 1 {
                        guard let fragments = self.pendingUdpFrames.removeValue(forKey: header.frameId) else { return }
                        let nals = (0..<Int(header.packetCount)).compactMap { fragments[$0] }
                        guard !nals.isEmpty else { return }
                        let frame = VideoFrame(
                            timestamp: UInt32(truncatingIfNeeded: header.captureTimeUs),
                            frameSequence: UInt32(truncatingIfNeeded: header.frameId),
                            keyframe: (header.flags & UdpMediaHeader.flagKey) != 0,
                            nals: nals
                        )
                        if frame.keyframe {
                            self.statsLock.lock()
                            self.lastKeyframeReceivedMs = Self.nowMs()
                            self.statsLock.unlock()
                        }
                        decoder.decode(frame)
                    }
                } catch {
                    os_log("MirroringSessionReceiver: UDP datagram error: %{public}@",
                           log: Self.log, type: .error, error.localizedDescription)
                }
            }

            newUdp.startReceiving()
            self.udpTransport = newUdp
            self.decoder = decoder

            // Single-use media token for the answer.
            let token = TcpMediaReceiver.generateToken(minLength: 32) ?? ""
            let answer = SessionAnswer(
                version: SignalingParser.version,
                deviceId: CertificateStore.deviceId,
                sessionId: offer.sessionId,
                transport: "udp",
                mediaPort: Int(newUdp.udpPort),
                video: offer.video,
                audio: offer.audio,
                security: SessionAnswerSecurity(token: token, mediaSecretHex: secretHex)
            )
            os_log("MirroringSessionReceiver: UDP answer created session=%{public}@ port=%{public}d",
                   log: Self.log, type: .info, offer.sessionId, Int(newUdp.udpPort))
            onAnswer?(answer)
        } catch {
            os_log("MirroringSessionReceiver: UDP setup failed: %{public}@",
                   log: Self.log, type: .error, error.localizedDescription)
            onConnectionFailed?(offer.sessionId, "media_failed", "UDP media setup failed: \(error.localizedDescription)")
        }
    }

    private func requestKeyframe(reason: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped, let sessionId = self.sessionId else { return }
            let now = Self.nowMs()
            guard now - self.lastKeyframeRequestMs >= 500 else { return }
            self.lastKeyframeRequestMs = now
            self.onKeyframeRequest?(KeyframeRequest(
                version: SignalingParser.version,
                deviceId: CertificateStore.deviceId,
                sessionId: sessionId,
                ssrc: self.remoteSsrc,
                reason: reason
            ))
        }
    }

    /// Send a 0x02 control packet (maxEdge, bitrateMbps, fps) to Android.
    func sendControl(maxEdge: Int, bitrateMbps: Int, fps: Int) {
        media?.sendControl(maxEdge: maxEdge, bitrateMbps: bitrateMbps, fps: fps)
    }

    private func startStats() {
        statsTimer?.cancel()
        statsLock.lock()
        totalBytes = 0
        framesDecoded = 0
        lastBytes = 0
        lastFrames = 0
        lastStatsTimeMs = Self.nowMs()
        lastRttMs = 0
        lastKeyframeReceivedMs = 0
        statsLock.unlock()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            self?.statsTick()
        }
        statsTimer = timer
        timer.resume()
    }

    private func stopStats() {
        statsTimer?.cancel()
        statsTimer = nil
    }

    private func statsTick() {
        guard !stopped else { return }
        let now = Self.nowMs()
        statsLock.lock()
        let bytes = totalBytes
        let frames = framesDecoded
        let previousBytes = lastBytes
        let previousFrames = lastFrames
        let previousTime = lastStatsTimeMs
        let rtt = lastRttMs
        let keyframeReceivedMs = lastKeyframeReceivedMs
        lastBytes = bytes
        lastFrames = frames
        lastStatsTimeMs = now
        statsLock.unlock()
        let elapsedMs = now - previousTime
        guard elapsedMs > 0 else { return }
        let elapsedSeconds = Double(elapsedMs) / 1000.0
        let bytesDelta = max(0, bytes - previousBytes)
        let framesDelta = max(0, frames - previousFrames)
        let fps = Int((Double(framesDelta) / elapsedSeconds).rounded())
        let framesPerSecond = Int(framesDelta)
        let bitrateMbps = Double(bytesDelta) * 8.0 / 1_000_000.0 / elapsedSeconds
        let decoderMetrics = decoder?.consumeMetrics()
            ?? H264VideoDecoder.Metrics(decodeErrors: 0, skipToKeyframe: 0, lastSkipReason: "none")
        let keyframeAgeMs: Int64 = keyframeReceivedMs > 0 ? max(0, now - keyframeReceivedMs) : -1
        let sessionShort = sessionId.map { String($0.prefix(8)) } ?? "none"
        os_log("DECODESTATS session=%{public}@ frames_decoded=%{public}d decode_errors=%{public}d skip_to_keyframe=%{public}d keyframe_age_ms=%{public}lld last_skip_reason=%{public}@",
               log: Self.log, type: .info,
               sessionShort,
               framesPerSecond,
               decoderMetrics.decodeErrors,
               decoderMetrics.skipToKeyframe,
               keyframeAgeMs,
               decoderMetrics.lastSkipReason)
        if let audioMetrics = audioPlayer?.metrics(),
           audioMetrics.configReceived || audioMetrics.framesReceived > 0 {
            os_log("AUDIOSTATS session=%{public}@ config=%{public}d frames_rx=%{public}d frames_decoded=%{public}d pcm_frames=%{public}d bytes=%{public}d engine=%{public}d silent=%{public}d",
                   log: Self.log, type: .info,
                   sessionShort,
                   audioMetrics.configByteCount,
                   audioMetrics.framesReceived,
                   audioMetrics.framesDecoded,
                   audioMetrics.pcmFramesDecoded,
                   audioMetrics.bytesReceived,
                   audioMetrics.engineRunning ? 1 : 0,
                   audioMetrics.silent ? 1 : 0)
        }
        onStats?(fps, bitrateMbps, rtt, framesPerSecond)
    }

    private func _stop() {
        guard !stopped else { return }
        stopped = true
        stopStats()
        media?.stopAndWait()
        media = nil
        udpTransport?.stop()
        udpTransport = nil
        audioPlayer?.stopAndWait()
        audioPlayer = nil
        decoder?.stop()
        decoder = nil
        DispatchQueue.main.async { [weak self] in
            self?.clearVideoSink()
        }
        sessionId = nil
        peerFingerprint = nil
        framesReceived = 0
        framesDecoded = 0
        lastKeyframeReceivedMs = 0
        onAnswer = nil
        onKeyframeRequest = nil
        onStats = nil
        onDecodedFrame = nil
        onFrameDecoded = nil
        onConnectionFailed = nil
        onHeartbeat = nil
        onMediaPeer = nil
        os_log("MirroringSessionReceiver: session stopped", log: Self.log, type: .info)
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
