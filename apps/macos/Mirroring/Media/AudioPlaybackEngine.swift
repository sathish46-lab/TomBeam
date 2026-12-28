import AVFoundation
import Foundation
import os

struct AudioFrame {
    let timestampUs: UInt64
    let data: [UInt8]
}

final class AudioPlaybackEngine {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "AudioPlayback")

    private let queue = DispatchQueue(label: "com.mirroring.macos.audio")
    private let queueKey = DispatchSpecificKey<Void>()
    private let audio: AudioParams
    private let metricsLock = NSLock()

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var converter: AVAudioConverter?
    private var compressedFormat: AVAudioFormat?
    private var pcmFormat: AVAudioFormat?
    private var configBytes: [UInt8]?
    private var configObserver: NSObjectProtocol?
    private var stopped = false
    private var lastNonSilentMs: Int64 = 0

    private var configReceived = false
    private var configByteCount = 0
    private var framesReceived = 0
    private var framesDecoded = 0
    private var pcmFramesDecoded = 0
    private var bytesReceived = 0
    private var engineRunning = false
    private var silent = false
    private var lastError: String?
    private var lastErrorLogMs: Int64 = 0

    struct Metrics {
        let configReceived: Bool
        let configByteCount: Int
        let framesReceived: Int
        let framesDecoded: Int
        let pcmFramesDecoded: Int
        let bytesReceived: Int
        let engineRunning: Bool
        let silent: Bool
        let lastError: String?
    }

    init(audio: AudioParams) {
        self.audio = audio
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        player?.stop()
        engine?.stop()
    }

    func setConfig(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        metricsLock.lock()
        configReceived = true
        configByteCount = bytes.count
        metricsLock.unlock()
        queue.async { [weak self] in
            self?.configure(bytes)
        }
    }

    func enqueue(_ frame: AudioFrame) {
        guard !frame.data.isEmpty else { return }
        metricsLock.lock()
        framesReceived += 1
        bytesReceived += frame.data.count
        metricsLock.unlock()
        queue.async { [weak self] in
            self?.decodeAndPlay(frame)
        }
    }

    func stopAndWait() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopOnQueue()
            return
        }
        queue.sync {
            stopOnQueue()
        }
    }

    func metrics() -> Metrics {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return Metrics(
            configReceived: configReceived,
            configByteCount: configByteCount,
            framesReceived: framesReceived,
            framesDecoded: framesDecoded,
            pcmFramesDecoded: pcmFramesDecoded,
            bytesReceived: bytesReceived,
            engineRunning: engineRunning,
            silent: silent,
            lastError: lastError
        )
    }

    private func stopOnQueue() {
        guard !stopped else { return }
        teardownAudio()
        stopped = true
        os_log("AudioPlaybackEngine: stopped", log: Self.log, type: .info)
    }

    private func teardownAudio() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        player?.stop()
        if let engine {
            engine.disconnectNodeInput(engine.mainMixerNode)
            engine.reset()
            engine.stop()
        }
        engine = nil
        player = nil
        converter = nil
        compressedFormat = nil
        pcmFormat = nil
        configBytes = nil
        setEngineRunning(false)
        stopped = false
    }

    private func configure(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        stopped = false
        if configBytes == bytes, converter != nil, engineRunning, engine?.isRunning == true {
            return
        }
        teardownAudio()
        configBytes = bytes

        let sampleRate = Double(audio.sampleRate)
        var inputDescription = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(audio.channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let compressed = AVAudioFormat(streamDescription: &inputDescription),
              let pcm = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: AVAudioChannelCount(audio.channels),
                interleaved: false
              ) else {
            recordError("unsupported AAC format \(audio.sampleRate)Hz \(audio.channels)ch")
            return
        }
        guard let newConverter = AVAudioConverter(from: compressed, to: pcm) else {
            recordError("could not create AAC decoder")
            return
        }
        newConverter.magicCookie = Data(bytes)

        let newEngine = AVAudioEngine()
        let newPlayer = AVAudioPlayerNode()
        newEngine.attach(newPlayer)
        newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: pcm)
        newEngine.prepare()
        do {
            try newEngine.start()
        } catch {
            recordError("AVAudioEngine failed to start: \(error.localizedDescription)")
            return
        }
        newPlayer.play()

        compressedFormat = compressed
        pcmFormat = pcm
        converter = newConverter
        engine = newEngine
        player = newPlayer
        lastNonSilentMs = Self.nowMs()
        setSilent(false)
        setEngineRunning(true)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                self?.restartEngine()
            }
        }
        os_log("AudioPlaybackEngine: AAC-LC decoder ready %{public}dHz %{public}dch config=%{public}d bytes",
               log: Self.log, type: .info, audio.sampleRate, audio.channels, bytes.count)
    }

    private func restartEngine() {
        guard !stopped, let bytes = configBytes else { return }
        os_log("AudioPlaybackEngine: output configuration changed, restarting", log: Self.log, type: .info)
        teardownAudio()
        configBytes = nil
        configure(bytes)
    }

    private func decodeAndPlay(_ frame: AudioFrame) {
        guard !stopped,
              let converter,
              let compressedFormat,
              let pcmFormat,
              let player,
              let engine,
              engine.isRunning else {
            return
        }
        let compressed = AVAudioCompressedBuffer(
            format: compressedFormat,
            packetCapacity: 1,
            maximumPacketSize: max(frame.data.count, 1)
        )
        guard let pcm = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 4096) else {
            recordError("could not allocate audio buffers")
            return
        }
        compressed.byteLength = UInt32(frame.data.count)
        compressed.packetCount = 1
        frame.data.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(compressed.data, base, frame.data.count)
            }
        }
        if let descriptions = compressed.packetDescriptions {
            descriptions[0] = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: 0,
                mDataByteSize: UInt32(frame.data.count)
            )
        }

        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: pcm, error: &conversionError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return compressed
        }
        if let conversionError {
            recordError("AAC decode failed: \(conversionError.localizedDescription)")
            return
        }
        if status == .error {
            recordError("AAC decode failed")
            return
        }
        let frameLength = Int(pcm.frameLength)
        guard frameLength > 0 else { return }
        updateSilence(pcm, frameLength: frameLength)
        player.scheduleBuffer(pcm, at: nil, options: [], completionHandler: nil)
        if !player.isPlaying {
            player.play()
        }
        metricsLock.lock()
        framesDecoded += 1
        pcmFramesDecoded += frameLength
        metricsLock.unlock()
    }

    private func updateSilence(_ pcm: AVAudioPCMBuffer, frameLength: Int) {
        var maxAbs: Float = 0
        if let channels = pcm.floatChannelData {
            let channelCount = Int(pcm.format.channelCount)
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for index in 0..<frameLength {
                    let value = abs(samples[index])
                    if value > maxAbs {
                        maxAbs = value
                        if maxAbs > 0.0001 { break }
                    }
                }
                if maxAbs > 0.0001 { break }
            }
        }
        let now = Self.nowMs()
        if maxAbs > 0.0001 {
            lastNonSilentMs = now
            metricsLock.lock()
            let wasSilent = silent
            silent = false
            metricsLock.unlock()
            if wasSilent {
                os_log("AudioPlaybackEngine: audio audible again", log: Self.log, type: .info)
            }
        } else if lastNonSilentMs > 0, now - lastNonSilentMs >= 3000 {
            metricsLock.lock()
            let alreadySilent = silent
            silent = true
            metricsLock.unlock()
            if !alreadySilent {
                os_log("AudioPlaybackEngine: decoded audio silent for 3s (source app may block playback capture)",
                       log: Self.log, type: .info)
            }
        }
    }

    private func setEngineRunning(_ value: Bool) {
        metricsLock.lock()
        engineRunning = value
        metricsLock.unlock()
    }

    private func setSilent(_ value: Bool) {
        metricsLock.lock()
        silent = value
        metricsLock.unlock()
    }

    private func recordError(_ message: String) {
        let now = Self.nowMs()
        metricsLock.lock()
        lastError = message
        let shouldLog = now - lastErrorLogMs >= 2000
        if shouldLog { lastErrorLogMs = now }
        metricsLock.unlock()
        if shouldLog {
            os_log("AudioPlaybackEngine: %{public}@", log: Self.log, type: .error, message)
        }
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
