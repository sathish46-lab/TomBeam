import Foundation
import Network
import os

/// Receives encrypted raw-media UDP datagrams for one Android -> Mac session.
/// Owns the UDP listener, AES-GCM open, replay window, H.264 depacketizer and
/// ping/pong handling. All state is serialized on `queue`.
final class RawMediaReceiver {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "RawMedia")

    private let queue = DispatchQueue(label: "com.mirroring.macos.rawmedia")
    private let queueKey = DispatchSpecificKey<Void>()

    private var listener: NWListener?
    private var connection: NWConnection?
    private var pingTimer: DispatchSourceTimer?
    private var offer: SessionOffer?
    private var crypto: MediaCrypto?
    private let depacketizer = H264Depacketizer()
    private let replayWindow = ReplayWindow()

    private var localSsrc: UInt32 = 0
    private var remoteSsrc: UInt32 = 0
    private var sequence: UInt32 = 0
    private var pendingSends: [[UInt8]] = []
    private var connectionReady = false
    private var started = false
    private var stopped = false
    private var failed = false
    private var lastKeyframeRequestMs: Int64 = 0
    private(set) var bytesReceived: Int64 = 0
    private(set) var lastRttMs: Int = 0

    var onAnswer: ((SessionAnswer) -> Void)?
    var onConnectionFailed: ((String, String) -> Void)?
    var onKeyframeRequest: ((KeyframeRequest) -> Void)?
    var onVideoFrame: ((VideoFrame) -> Void)?
    var onPacket: ((Int) -> Void)?
    var onRttUpdated: ((Int) -> Void)?

    init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    func start(offer: SessionOffer) {
        queue.async { [weak self] in
            self?._start(offer)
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

    private func _start(_ offer: SessionOffer) {
        guard !started, !stopped else { return }
        started = true
        self.offer = offer

        guard offer.transport == "wifi" else {
            fail(code: "negotiation_failed", message: "USB media transport is not available yet.")
            return
        }
        guard offer.video.codec == "h264" else {
            fail(code: "negotiation_failed", message: "Only H.264 video is supported in this build.")
            return
        }
        let mediaCrypto: MediaCrypto
        do {
            mediaCrypto = try MediaCrypto(keyHex: offer.security.keyHex, saltHex: offer.security.saltHex)
        } catch {
            fail(code: "protocol_error", message: "The media encryption parameters were invalid.")
            return
        }
        crypto = mediaCrypto
        remoteSsrc = offer.security.ssrc
        localSsrc = offer.security.ssrc ^ 0xFFFF_FFFF
        sequence = 0
        bytesReceived = 0
        lastRttMs = 0
        connectionReady = false

        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters, on: .any)
        } catch {
            fail(code: "media_failed", message: "The Mac media socket could not be opened.")
            return
        }
        listener = newListener
        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleIncoming(connection: connection)
        }
        newListener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                self.listenerBecameReady()
            case .failed(let error):
                os_log("RawMediaReceiver: listener failed %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                self.fail(code: "media_failed", message: "The Mac media socket could not listen.")
            case .cancelled:
                break
            case .waiting(let error):
                os_log("RawMediaReceiver: listener waiting %{public}@",
                       log: Self.log, type: .info, error.localizedDescription)
            default:
                break
            }
        }
        newListener.start(queue: queue)
    }

    private func listenerBecameReady() {
        guard let offer, let listener else { return }
        guard let port = listener.port?.rawValue else {
            fail(code: "media_failed", message: "The Mac media socket did not get a port.")
            return
        }
        let answer = SessionAnswer(
            version: SignalingParser.version,
            deviceId: CertificateStore.deviceId,
            sessionId: offer.sessionId,
            transport: "wifi",
            mediaPort: Int(port),
            video: offer.video,
            audio: offer.audio
        )
        os_log("RawMediaReceiver: listening on UDP %{public}d for session %{public}@",
               log: Self.log, type: .info, Int(port), offer.sessionId)
        onAnswer?(answer)
    }

    private func handleIncoming(connection: NWConnection) {
        guard !stopped, let offer else {
            connection.cancel()
            return
        }
        if let existing = self.connection {
            // One UDP flow per session. Ignore duplicate/stale flows.
            if existing !== connection {
                connection.cancel()
            }
            return
        }
        if case let .hostPort(_, port) = connection.endpoint,
           Int(port.rawValue) != offer.mediaPort {
            os_log("RawMediaReceiver: rejecting UDP flow from unexpected port %{public}d",
                   log: Self.log, type: .info, Int(port.rawValue))
            connection.cancel()
            return
        }
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else { return }
            switch state {
            case .ready:
                self.connectionReady = true
                self.flushPendingSends()
                self.startPingTimer()
            case .failed(let error):
                os_log("RawMediaReceiver: UDP connection failed %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                self.connectionReady = false
            case .cancelled:
                self.connectionReady = false
            default:
                break
            }
        }
        receiveLoop(on: connection)
        connection.start(queue: queue)
    }

    private func receiveLoop(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection, !self.stopped else { return }
            if let data {
                self.handleDatagram(Array(data))
            }
            if error == nil {
                self.receiveLoop(on: connection)
            }
        }
    }

    private func handleDatagram(_ datagram: [UInt8]) {
        guard !stopped, !failed, let crypto else { return }
        let opened: (header: MediaHeader, payload: [UInt8])
        do {
            opened = try crypto.open(datagram)
        } catch {
            return
        }
        let header = opened.header
        guard header.ssrc == remoteSsrc else { return }
        guard replayWindow.accept(header.sequence) else { return }

        bytesReceived += Int64(datagram.count)
        onPacket?(datagram.count)
        switch header.type {
        case MediaWire.typeVideo:
            let result = depacketizer.push(header: header, payload: opened.payload)
            if result.needsKeyframe {
                requestKeyframe(reason: "packet_loss")
            }
            if let frame = result.frame {
                onVideoFrame?(frame)
            }
        case MediaWire.typePing:
            sendPong(for: header, payload: opened.payload)
        case MediaWire.typePong:
            if opened.payload.count >= 8 {
                let sentAt = Self.readU64(opened.payload)
                let now = Self.nowMs()
                let rtt = Int(max(0, min(9_999, now - sentAt)))
                lastRttMs = rtt
                onRttUpdated?(rtt)
            }
        case MediaWire.typeKeyframeRequest:
            onKeyframeRequest?(KeyframeRequest(
                version: SignalingParser.version,
                deviceId: CertificateStore.deviceId,
                sessionId: offer?.sessionId ?? "",
                ssrc: remoteSsrc,
                reason: "packet_loss"
            ))
        default:
            break
        }
    }

    private func requestKeyframe(reason: String) {
        let now = Self.nowMs()
        if now - lastKeyframeRequestMs < 500 { return }
        lastKeyframeRequestMs = now
        guard let offer else { return }
        onKeyframeRequest?(KeyframeRequest(
            version: SignalingParser.version,
            deviceId: CertificateStore.deviceId,
            sessionId: offer.sessionId,
            ssrc: remoteSsrc,
            reason: reason
        ))
    }

    private func startPingTimer() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            self?.sendPing()
        }
        pingTimer = timer
        timer.resume()
    }

    private func nextSequence() -> UInt32 {
        sequence = sequence &+ 1
        if sequence == 0 { sequence = 1 }
        return sequence
    }

    private func sendPing() {
        guard !stopped, !failed, connectionReady, let crypto else { return }
        let now = Self.nowMs()
        var payload = [UInt8](repeating: 0, count: 8)
        Self.writeU64(&payload, now)
        let header = MediaHeader(
            type: MediaWire.typePing,
            flags: 0,
            codec: MediaWire.codecNone,
            sequence: nextSequence(),
            timestamp: UInt32(truncatingIfNeeded: now),
            ssrc: localSsrc,
            frameSequence: 0,
            fragmentIndex: 0,
            fragmentCount: 1,
            payloadLength: UInt16(payload.count)
        )
        send(header: header, payload: payload, crypto: crypto)
    }

    private func sendPong(for ping: MediaHeader, payload: [UInt8]) {
        guard !stopped, !failed, let crypto else { return }
        let header = MediaHeader(
            type: MediaWire.typePong,
            flags: 0,
            codec: MediaWire.codecNone,
            sequence: nextSequence(),
            timestamp: ping.timestamp,
            ssrc: localSsrc,
            frameSequence: 0,
            fragmentIndex: 0,
            fragmentCount: 1,
            payloadLength: UInt16(payload.count)
        )
        send(header: header, payload: payload, crypto: crypto)
    }

    private func send(header: MediaHeader, payload: [UInt8], crypto: MediaCrypto) {
        guard let datagram = try? crypto.seal(header: header, payload: payload) else { return }
        sendRaw(datagram)
    }

    private func sendRaw(_ bytes: [UInt8]) {
        guard !stopped, let connection else { return }
        if !connectionReady {
            if pendingSends.count < 16 { pendingSends.append(bytes) }
            return
        }
        connection.send(content: Data(bytes), completion: .contentProcessed { _ in })
    }

    private func flushPendingSends() {
        let pending = pendingSends
        pendingSends.removeAll()
        for bytes in pending {
            connection?.send(content: Data(bytes), completion: .contentProcessed { _ in })
        }
    }

    private func fail(code: String, message: String) {
        guard !failed, !stopped else { return }
        failed = true
        os_log("RawMediaReceiver: failed code=%{public}@ message=%{public}@",
               log: Self.log, type: .error, code, message)
        onConnectionFailed?(code, message)
        _stop()
    }

    private func _stop() {
        guard !stopped else { return }
        stopped = true
        pingTimer?.cancel()
        pingTimer = nil
        listener?.cancel()
        listener = nil
        connection?.cancel()
        connection = nil
        connectionReady = false
        pendingSends.removeAll()
        crypto = nil
        onAnswer = nil
        onConnectionFailed = nil
        onKeyframeRequest = nil
        onVideoFrame = nil
        onPacket = nil
        onRttUpdated = nil
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func writeU64(_ bytes: inout [UInt8], _ value: Int64) {
        let unsigned = UInt64(bitPattern: value)
        for i in 0..<8 {
            bytes[i] = UInt8((unsigned >> ((7 - i) * 8)) & 0xFF)
        }
    }

    private static func readU64(_ bytes: [UInt8]) -> Int64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(bytes[i])
        }
        return Int64(bitPattern: value)
    }
}
