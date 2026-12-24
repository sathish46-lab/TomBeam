import Foundation
import Network
import os

/// Receives encrypted raw-media TCP stream from Android for one session.
/// Owns the TCP listener, frame framing parser (0x01 video NALs) and
/// control channel (0x02 maxEdge/bitrateMbps) back to Android.
final class TcpMediaReceiver {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "TcpMedia")

    private let queue = DispatchQueue(label: "com.mirroring.macos.tcpmedia")
    private let queueKey = DispatchSpecificKey<Void>()

    private var listener: NWListener?
    private var connection: NWConnection?
    private var stopped = false
    private var failed = false

    private var remoteSsrc: UInt32 = 0  // kept for API parity; TCP control is trusted
    private var lastRttMs: Int = 0

    var onAnswer: ((SessionAnswer) -> Void)?
    var onConnectionFailed: ((String, String) -> Void)?
    var onKeyframeRequest: ((KeyframeRequest) -> Void)?
    var onVideoFrame: ((VideoFrame) -> Void)?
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

    /// Send a 0x02 control packet (maxEdge, bitrateMbps) to Android.
    func sendControl(maxEdge: Int, bitrateMbps: Int) {
        queue.async { [weak self] in
            self?._sendControl(maxEdge: maxEdge, bitrateMbps: bitrateMbps)
        }
    }

    private func _start(_ offer: SessionOffer) {
        guard !stopped, !failed else { return }
        remoteSsrc = offer.security.ssrc

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: parameters, on: .any)
            listener = newListener

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleIncoming(connection: connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    self.listenerBecameReady(offer: offer)
                case .failed(let error):
                    os_log("TcpMediaReceiver: listener failed %{public}@",
                           log: Self.log, type: .error, error.localizedDescription)
                    self.fail(code: "media_failed", message: "The Mac media socket could not listen.")
                case .cancelled:
                    break
                case .waiting(let error):
                    os_log("TcpMediaReceiver: listener waiting %{public}@",
                           log: Self.log, type: .info, error.localizedDescription)
                default:
                    break
                }
            }
            newListener.start(queue: queue)
        } catch {
            fail(code: "media_failed", message: "The Mac media socket could not be opened.")
        }
    }

    private func listenerBecameReady(offer: SessionOffer) {
        guard let listener else { return }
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
        os_log("TcpMediaReceiver: listening on TCP %{public}d for session %{public}@",
               log: Self.log, type: .info, Int(port), offer.sessionId)
        onAnswer?(answer)
    }

    private func handleIncoming(connection: NWConnection) {
        guard !stopped else {
            connection.cancel()
            return
        }
        if let existing = self.connection {
            if existing !== connection {
                connection.cancel()
            }
            return
        }
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else { return }
            switch state {
            case .ready:
                self.receiveLoop(on: connection)
            case .failed(let error):
                os_log("TcpMediaReceiver: TCP connection failed %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
            case .cancelled:
                self.connectionReady = false
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private var connectionReady = false

    private func receiveLoop(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection, !self.stopped else { return }
            if let data, !data.isEmpty {
                self.parseStream(Array(data))
            }
            if error == nil {
                self.receiveLoop(on: connection)
            }
        }
    }

    // TCP is a byte stream; frame boundaries are not preserved across receiveMessage.
    // Buffer incoming bytes and split on the 5-byte framing header.
    private var streamBuffer: [UInt8] = []

    private func parseStream(_ bytes: [UInt8]) {
        streamBuffer.append(contentsOf: bytes)
        while streamBuffer.count >= 1 {
            let type = streamBuffer[0]
            guard type == 0x01 else {
                // Unknown or control-like byte on the media stream; drop and resync.
                streamBuffer.removeFirst()
                continue
            }
            guard streamBuffer.count >= 5 else { return }
            let len = Int((UInt32(streamBuffer[1]) << 24) |
                          (UInt32(streamBuffer[2]) << 16) |
                          (UInt32(streamBuffer[3]) << 8) |
                          UInt32(streamBuffer[4]))
            guard len > 0, len <= 4_000_000 else {
                os_log("TcpMediaReceiver: invalid NAL length %{public}d", log: Self.log, type: .error, len)
                streamBuffer.removeAll()
                return
            }
            guard streamBuffer.count >= 5 + len else { return }
            let nal = Array(streamBuffer[5..<5 + len])
            streamBuffer.removeFirst(5 + len)
            onVideoFrame?(VideoFrame(
                timestamp: 0,
                frameSequence: 0,
                keyframe: isKeyframe(nal: nal),
                nals: [nal]
            ))
        }
    }

    private func isKeyframe(nal: [UInt8]) -> Bool {
        guard nal.count > 0 else { return false }
        let nalType = (nal[0] >> 1) & 0x1F
        return nalType == 5 // IDR
    }

    private func _sendControl(maxEdge: Int, bitrateMbps: Int) {
        guard !stopped, !failed, connectionReady, let connection else { return }
        var payload = [UInt8](repeating: 0, count: 4)
        payload[0] = UInt8((maxEdge >> 8) & 0xFF)
        payload[1] = UInt8(maxEdge & 0xFF)
        payload[2] = UInt8((bitrateMbps >> 8) & 0xFF)
        payload[3] = UInt8(bitrateMbps & 0xFF)
        var frame = [UInt8](repeating: 0, count: 5)
        frame[0] = 0x02
        frame[1] = payload[0]
        frame[2] = payload[1]
        frame[3] = payload[2]
        frame[4] = payload[3]
        connection.send(content: Data(frame), completion: .contentProcessed { _ in })
    }

    private func fail(code: String, message: String) {
        guard !failed, !stopped else { return }
        failed = true
        os_log("TcpMediaReceiver: failed code=%{public}@ message=%{public}@",
               log: Self.log, type: .error, code, message)
        onConnectionFailed?(code, message)
        _stop()
    }

    private func _stop() {
        guard !stopped else { return }
        stopped = true
        listener?.cancel()
        listener = nil
        connection?.cancel()
        connection = nil
        connectionReady = false
        streamBuffer.removeAll()
        onAnswer = nil
        onConnectionFailed = nil
        onKeyframeRequest = nil
        onVideoFrame = nil
        onRttUpdated = nil
    }
}
