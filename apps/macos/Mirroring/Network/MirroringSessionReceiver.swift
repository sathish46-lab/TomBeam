import CoreMedia
import Foundation
import os

/// Handles one incoming Android -> Mac raw-media session.
/// Owns the UDP receiver, VideoToolbox decoder and frame delivery to the display view.
final class MirroringSessionReceiver {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")

    private let queue = DispatchQueue(label: "com.mirroring.macos.receiver")
    private let queueKey = DispatchSpecificKey<Void>()
    private let statsLock = NSLock()

    private var media: RawMediaReceiver?
    private var decoder: H264VideoDecoder?
    private var videoView: VideoDisplayView?
    private var latestSampleBuffer: CMSampleBuffer?
    private var sessionId: String?
    private var remoteSsrc: UInt32 = 0

    private var statsTimer: DispatchSourceTimer?
    private var totalBytes: Int64 = 0
    private var framesDecoded: Int64 = 0
    private var lastBytes: Int64 = 0
    private var lastFrames: Int64 = 0
    private var lastStatsTimeMs: Int64 = 0
    private var lastRttMs: Int = 0

    private var stopped = false
    private var lastKeyframeRequestMs: Int64 = 0

    var onAnswer: ((SessionAnswer) -> Void)?
    var onKeyframeRequest: ((KeyframeRequest) -> Void)?
    var onStats: ((Int, Double, Int, Int) -> Void)?
    var onDecodedFrame: ((CGSize) -> Void)?
    var onConnectionFailed: ((String, String, String) -> Void)?

    init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    func setVideoRenderer(_ view: VideoDisplayView?) {
        if Thread.isMainThread {
            videoView = view
            if let view, let latestSampleBuffer {
                view.enqueue(latestSampleBuffer)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.setVideoRenderer(view)
            }
        }
    }

    func start(offer: SessionOffer, remoteHost: String?) {
        queue.async { [weak self] in
            self?._start(offer: offer, remoteHost: remoteHost)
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

    private func _start(offer: SessionOffer, remoteHost: String?) {
        guard !stopped else { return }
        sessionId = offer.sessionId
        remoteSsrc = offer.security.ssrc
        os_log("MirroringSessionReceiver: starting raw session=%{public}@ remote=%{public}@",
               log: Self.log, type: .info, offer.sessionId, remoteHost ?? "unknown")

        let newMedia = RawMediaReceiver()
        let newDecoder = H264VideoDecoder()
        media = newMedia
        decoder = newDecoder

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
        newMedia.onPacket = { [weak self] count in
            guard let self else { return }
            self.statsLock.lock()
            self.totalBytes += Int64(count)
            self.statsLock.unlock()
        }
        newMedia.onRttUpdated = { [weak self] rtt in
            guard let self else { return }
            self.statsLock.lock()
            self.lastRttMs = rtt
            self.statsLock.unlock()
        }
        newMedia.onVideoFrame = { frame in
            newDecoder.decode(frame)
        }

        newDecoder.onDecodedFrame = { [weak self] sampleBuffer, size in
            guard let self else { return }
            self.statsLock.lock()
            self.framesDecoded += 1
            self.statsLock.unlock()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.latestSampleBuffer = sampleBuffer
                self.videoView?.enqueue(sampleBuffer)
            }
            self.queue.async {
                self.onDecodedFrame?(size)
            }
        }
        newDecoder.onDecodeError = { [weak self] in
            self?.requestKeyframe(reason: "decode_error")
        }

        newMedia.start(offer: offer)
        startStats()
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

    private func startStats() {
        statsTimer?.cancel()
        statsLock.lock()
        totalBytes = 0
        framesDecoded = 0
        lastBytes = 0
        lastFrames = 0
        lastStatsTimeMs = Self.nowMs()
        lastRttMs = 0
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
        onStats?(fps, bitrateMbps, rtt, framesPerSecond)
    }

    private func _stop() {
        guard !stopped else { return }
        stopped = true
        stopStats()
        media?.stopAndWait()
        media = nil
        decoder?.stop()
        decoder = nil
        DispatchQueue.main.async { [weak self] in
            self?.latestSampleBuffer = nil
            self?.videoView?.clear()
        }
        sessionId = nil
        onAnswer = nil
        onKeyframeRequest = nil
        onStats = nil
        onDecodedFrame = nil
        onConnectionFailed = nil
        os_log("MirroringSessionReceiver: session stopped", log: Self.log, type: .info)
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
