import Foundation
import Network
import os
import Security

/// Receives raw-media TCP stream from Android for one session.
/// The listener requires mutual TLS with the paired phone certificate, accepts
/// exactly one connection carrying the single-use session token, then closes
/// the listener. Owns the framing parser (0x05 video frames, legacy 0x01 NALs)
/// and control channel (0x02 maxEdge/bitrateMbps/fps) back to Android.
final class TcpMediaReceiver {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "TcpMedia")

    private let queue = DispatchQueue(label: "com.mirroring.macos.tcpmedia")
    private let queueKey = DispatchSpecificKey<Void>()

    private let expectedPeerFingerprint: String
    private let identity: SecIdentity?
    private let connectTimeout: TimeInterval
    private let requiredTokenLength = 32

    private var listener: NWListener?
    private var connection: NWConnection?
    private var stopped = false
    private var failed = false
    private var authorized = false
    private var connectionReady = false

    private var sessionId = ""
    private var expectedToken = ""
    private var authBuffer: [UInt8] = []
    private var deadlineWorkItem: DispatchWorkItem?

    private var remoteSsrc: UInt32 = 0
    private var lastRttMs: Int = 0
    private var lastPingTimestampMs: Int64 = 0
    private var frameSequence: UInt32 = 0

    private var pingTimer: DispatchSourceTimer?

    var onAnswer: ((SessionAnswer) -> Void)?
    var onConnectionFailed: ((String, String) -> Void)?
    var onKeyframeRequest: ((KeyframeRequest) -> Void)?
    var onVideoFrame: ((VideoFrame) -> Void)?
    var onVideoBytes: ((Int) -> Void)?
    var onAudioConfig: (([UInt8]) -> Void)?
    var onAudioFrame: ((AudioFrame) -> Void)?
    var onRttUpdated: ((Int) -> Void)?
    var onHeartbeat: (() -> Void)?
    var onMediaPeer: ((String) -> Void)?

    init(
        expectedPeerFingerprint: String,
        identity: SecIdentity? = CertificateStore.secIdentity,
        connectTimeout: TimeInterval = 10
    ) {
        self.expectedPeerFingerprint = expectedPeerFingerprint.lowercased()
        self.identity = identity
        self.connectTimeout = connectTimeout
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

    /// Send a 0x02 control packet (maxEdge, bitrateMbps, fps) to Android.
    func sendControl(maxEdge: Int, bitrateMbps: Int, fps: Int) {
        queue.async { [weak self] in
            self?._sendControl(maxEdge: maxEdge, bitrateMbps: bitrateMbps, fps: fps)
        }
    }

    private func _start(_ offer: SessionOffer) {
        guard !stopped, !failed else { return }
        guard Self.isValidFingerprint(expectedPeerFingerprint) else {
            fail(code: "media_failed", message: "The Mac could not verify the phone identity.")
            return
        }
        guard let identity else {
            fail(code: "media_failed", message: "The Mac media identity is unavailable.")
            return
        }
        guard let local = sec_identity_create(identity) else {
            fail(code: "media_failed", message: "The Mac media identity is unavailable.")
            return
        }
        guard let token = Self.generateToken(minLength: requiredTokenLength) else {
            fail(code: "media_failed", message: "The Mac could not create a media session token.")
            return
        }

        sessionId = offer.sessionId
        expectedToken = token
        remoteSsrc = offer.security.ssrc

        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_local_identity(sec, local)
        sec_protocol_options_set_peer_authentication_required(sec, true)
        sec_protocol_options_set_verify_block(sec, { [weak self] _, trust, complete in
            guard let self, !self.stopped, !self.failed else {
                complete(false)
                return
            }
            let ref = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(ref) as? [SecCertificate],
                  let leaf = chain.first else {
                os_log("TcpMediaReceiver: TLS peer had no certificate",
                       log: Self.log, type: .error)
                complete(false)
                return
            }
            let fingerprint = Self.fingerprint(leaf)
            let accepted = fingerprint == self.expectedPeerFingerprint
            if !accepted {
                os_log("TcpMediaReceiver: TLS peer rejected fingerprint=%{public}@",
                       log: Self.log, type: .error,
                       String(fingerprint.prefix(8)))
            }
            complete(accepted)
        }, queue)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)

        let listenPort: NWEndpoint.Port = (offer.transport == "usb")
            ? (NWEndpoint.Port(rawValue: UInt16(USBDeviceManager.usbMediaPort)) ?? .any)
            : .any
        do {
            let newListener = try NWListener(using: parameters, on: listenPort)
            listener = newListener
            os_log("TcpMediaReceiver: MEDIA_STEP 4/8 TLS listener created",
                   log: Self.log, type: .info)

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
            os_log("TcpMediaReceiver: listener create failed %{public}@: %{public}@",
                   log: Self.log, type: .error,
                   String(describing: type(of: error)), error.localizedDescription)
            fail(code: "media_failed", message: "The Mac media socket could not be opened.")
        }
    }

    private func listenerBecameReady(offer: SessionOffer) {
        guard let listener else { return }
        guard let port = listener.port?.rawValue else {
            fail(code: "media_failed", message: "The Mac media socket did not get a port.")
            return
        }
        armDeadline()
        let answer = SessionAnswer(
            version: SignalingParser.version,
            deviceId: CertificateStore.deviceId,
            sessionId: offer.sessionId,
            transport: offer.transport == "usb" ? "usb" : "wifi",
            mediaPort: Int(port),
            video: offer.video,
            audio: offer.audio,
            security: SessionAnswerSecurity(token: expectedToken, mediaSecretHex: nil)
        )
        os_log("TcpMediaReceiver: MEDIA_STEP 3/8 media port and host chosen port=%{public}d",
               log: Self.log, type: .info, Int(port))
        os_log("TcpMediaReceiver: MEDIA_STEP 1/8 answer created session=%{public}@",
               log: Self.log, type: .info, offer.sessionId)
        os_log("TcpMediaReceiver: listening on mTLS TCP %{public}d for session %{public}@",
               log: Self.log, type: .info, Int(port), offer.sessionId)
        onAnswer?(answer)
    }

    private func armDeadline() {
        deadlineWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped, !self.failed, !self.authorized else { return }
            os_log("TcpMediaReceiver: media connect timeout",
                   log: Self.log, type: .error)
            self.fail(code: "timeout",
                      message: "The phone did not connect to the media socket in time.")
        }
        deadlineWorkItem = work
        queue.asyncAfter(deadline: .now() + connectTimeout, execute: work)
    }

    private func cancelDeadline() {
        deadlineWorkItem?.cancel()
        deadlineWorkItem = nil
    }

    private func handleIncoming(connection: NWConnection) {
        guard !stopped, !failed, !authorized else {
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
        authBuffer.removeAll()
        connectionReady = false
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else { return }
            switch state {
            case .ready:
                guard !self.stopped, !self.failed, !self.authorized else {
                    connection.cancel()
                    return
                }
                guard let fingerprint = Self.peerFingerprint(connection),
                      fingerprint == self.expectedPeerFingerprint else {
                    os_log("TcpMediaReceiver: media peer certificate mismatch",
                           log: Self.log, type: .error)
                    self.reject(connection)
                    return
                }
                os_log("TcpMediaReceiver: MEDIA_STEP 6/8 TLS handshake done pin=%{public}@",
                       log: Self.log, type: .info, String(fingerprint.prefix(8)))
                self.readAuth(on: connection)
            case .failed(let error):
                os_log("TcpMediaReceiver: media connection failed %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                if self.connection === connection {
                    self.connection = nil
                    self.connectionReady = false
                    self.authBuffer.removeAll()
                }
            case .cancelled:
                if self.connection === connection {
                    self.connection = nil
                    self.connectionReady = false
                    self.authBuffer.removeAll()
                }
            default:
                break
            }
        }
        os_log("TcpMediaReceiver: MEDIA_STEP 5/8 connect started",
               log: Self.log, type: .info)
        connection.start(queue: queue)
    }

    private func readAuth(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512) {
            [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.connection === connection,
                  !self.stopped, !self.failed, !self.authorized else { return }
            if let data, !data.isEmpty {
                self.authBuffer.append(contentsOf: data)
            }
            if let newline = self.authBuffer.firstIndex(of: 0x0A) {
                let line = Array(self.authBuffer[..<newline])
                let extra = Array(self.authBuffer[(newline + 1)...])
                self.authBuffer.removeAll()
                guard line.count <= 512,
                      let text = String(bytes: line, encoding: .utf8) else {
                    self.reject(connection)
                    return
                }
                os_log("TcpMediaReceiver: MEDIA_STEP 7/8 token received",
                       log: Self.log, type: .info)
                self.verifyAuth(text, extra: extra, on: connection)
                return
            }
            if self.authBuffer.count > 512 || error != nil || isComplete {
                if let error {
                    os_log("TcpMediaReceiver: readAuth error %{public}@",
                           log: Self.log, type: .error, error.localizedDescription)
                }
                self.reject(connection)
                return
            }
            self.readAuth(on: connection)
        }
    }

    private func verifyAuth(_ line: String, extra: [UInt8], on connection: NWConnection) {
        let expected = "MRM1 \(sessionId) \(expectedToken)"
        let valid = Self.constantTimeEquals(Data(line.utf8), Data(expected.utf8))
        guard valid else {
            os_log("TcpMediaReceiver: media authorization rejected session=%{public}@",
                   log: Self.log, type: .error, sessionId)
            reject(connection)
            return
        }
        authorized = true
        cancelDeadline()
        connectionReady = true
        startPingTimer()
        if let host = Self.remoteHost(of: connection) {
            onMediaPeer?(host)
        }
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil

        let ack = Data("MRM1 OK\n".utf8)
        connection.send(content: ack, completion: .contentProcessed { [weak self] error in
            if let error {
                os_log("TcpMediaReceiver: media auth ack failed %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                self?.queue.async { self?.fail(code: "media_failed",
                                              message: "The Mac could not confirm the media connection.") }
            }
        })
        os_log("TcpMediaReceiver: MEDIA_STEP 8/8 token accepted session=%{public}@",
               log: Self.log, type: .info, sessionId)
        os_log("TcpMediaReceiver: media authorized session=%{public}@", log: Self.log, type: .info, sessionId)
        if !extra.isEmpty {
            parseStream(extra)
        }
        receiveLoop(on: connection)
    }

    private func reject(_ connection: NWConnection) {
        connection.cancel()
        if self.connection === connection {
            self.connection = nil
            self.connectionReady = false
            self.authBuffer.removeAll()
        }
    }

    private var streamBuffer: [UInt8] = []

    private func receiveLoop(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, !self.stopped else { return }
            if let data, !data.isEmpty {
                self.parseStream(Array(data))
            }
            if error == nil && !isComplete {
                self.receiveLoop(on: connection)
            }
        }
    }

    // TCP is a byte stream; frame boundaries are not preserved across receiveMessage.
    // Buffer incoming bytes and split on the 5-byte framing header.
    private func parseStream(_ bytes: [UInt8]) {
        streamBuffer.append(contentsOf: bytes)
        while streamBuffer.count >= 5 {
            let type = streamBuffer[0]
            let len = Int((UInt32(streamBuffer[1]) << 24) |
                          (UInt32(streamBuffer[2]) << 16) |
                          (UInt32(streamBuffer[3]) << 8) |
                          UInt32(streamBuffer[4]))
            guard len > 0, len <= 4_000_000 else {
                os_log("TcpMediaReceiver: invalid payload length %{public}d for type %{public}d",
                       log: Self.log, type: .error, len, type)
                streamBuffer.removeAll()
                return
            }
            guard streamBuffer.count >= 5 + len else { return }
            let payload = Array(streamBuffer[5..<5 + len])
            streamBuffer.removeFirst(5 + len)

            switch type {
            case 0x05: // complete video frame (timestamp + keyframe + NAL list)
                parseVideoFrame(payload)
            case 0x06:
                parseAudioFrame(payload)
            case 0x07:
                guard !payload.isEmpty else {
                    os_log("TcpMediaReceiver: empty audio config",
                           log: Self.log, type: .error)
                    return
                }
                onAudioConfig?(payload)
            case 0x01: // legacy single video NAL
                onVideoBytes?(payload.count)
                frameSequence &+= 1
                onVideoFrame?(VideoFrame(
                    timestamp: 0,
                    frameSequence: frameSequence,
                    keyframe: isKeyframe(nal: payload),
                    nals: [payload]
                ))
            case 0x03: // ping from Android — echo back as pong
                _sendPong(payload: payload)
                onHeartbeat?()
            case 0x04: // pong from Android — measure RTT
                if payload.count >= 8 {
                    let sentAt = Self.readI64(payload)
                    let now = Self.nowMs()
                    let rtt = Int(max(0, min(9_999, now - sentAt)))
                    lastRttMs = rtt
                    onRttUpdated?(rtt)
                }
            default:
                os_log("TcpMediaReceiver: unknown frame type %{public}d", log: Self.log, type: .error, type)
            }
        }
    }

    private func parseVideoFrame(_ payload: [UInt8]) {
        guard payload.count >= 11 else {
            os_log("TcpMediaReceiver: truncated video frame header %{public}d",
                   log: Self.log, type: .error, payload.count)
            return
        }
        let timestampUs = UInt64(bitPattern: Self.readI64(Array(payload[0..<8])))
        let flags = payload[8]
        let nalCount = Int((UInt16(payload[9]) << 8) | UInt16(payload[10]))
        guard nalCount > 0, nalCount <= 4096 else {
            os_log("TcpMediaReceiver: invalid video frame nal_count %{public}d",
                   log: Self.log, type: .error, nalCount)
            return
        }
        var pos = 11
        var nals: [[UInt8]] = []
        nals.reserveCapacity(nalCount)
        var totalBytes = 0
        for _ in 0..<nalCount {
            guard pos + 4 <= payload.count else {
                os_log("TcpMediaReceiver: truncated NAL length", log: Self.log, type: .error)
                return
            }
            let len = Int((UInt32(payload[pos]) << 24) |
                          (UInt32(payload[pos + 1]) << 16) |
                          (UInt32(payload[pos + 2]) << 8) |
                          UInt32(payload[pos + 3]))
            pos += 4
            guard len > 0, len <= 4_000_000, pos + len <= payload.count else {
                os_log("TcpMediaReceiver: invalid NAL length %{public}d", log: Self.log, type: .error, len)
                return
            }
            nals.append(Array(payload[pos..<(pos + len)]))
            totalBytes += len
            pos += len
        }
        guard pos == payload.count else {
            os_log("TcpMediaReceiver: trailing video frame bytes", log: Self.log, type: .error)
            return
        }
        let idr = nals.contains { isKeyframe(nal: $0) }
        let keyframe = (flags & 0x01) != 0 || idr
        frameSequence &+= 1
        let ts90k = UInt32(truncatingIfNeeded: (timestampUs &* 90) / 1000)
        onVideoBytes?(totalBytes)
        onVideoFrame?(VideoFrame(
            timestamp: ts90k,
            frameSequence: frameSequence,
            keyframe: keyframe,
            nals: nals
        ))
    }

    private func parseAudioFrame(_ payload: [UInt8]) {
        guard payload.count >= 9 else {
            os_log("TcpMediaReceiver: truncated audio frame %{public}d",
                   log: Self.log, type: .error, payload.count)
            return
        }
        let timestampUs = UInt64(bitPattern: Self.readI64(Array(payload[0..<8])))
        let data = Array(payload[8...])
        guard !data.isEmpty else {
            os_log("TcpMediaReceiver: empty audio access unit",
                   log: Self.log, type: .error)
            return
        }
        onAudioFrame?(AudioFrame(timestampUs: timestampUs, data: data))
    }

    /// Reply to an Android ping with a 0x04 pong echoing the 8-byte timestamp.
    private func startPingTimer() {
        stopPingTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            self?._sendPing()
        }
        pingTimer = timer
        timer.resume()
    }

    private func stopPingTimer() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func _sendPing() {
        guard !stopped, !failed, connectionReady, let connection else { return }
        let now = Self.nowMs()
        lastPingTimestampMs = now
        var payload = [UInt8](repeating: 0, count: 8)
        for i in 0..<8 {
            payload[i] = UInt8((now >> (56 - i * 8)) & 0xFF)
        }
        var frame = [UInt8](repeating: 0, count: 13) // type + 4-byte length + 8-byte payload
        frame[0] = 0x03
        frame[1] = 0x00
        frame[2] = 0x00
        frame[3] = 0x00
        frame[4] = 0x08
        for i in 0..<8 { frame[5 + i] = payload[i] }
        connection.send(content: Data(frame), completion: .contentProcessed { _ in })
    }

    private func _sendPong(payload: [UInt8]) {
        guard !stopped, !failed, connectionReady, let connection, payload.count >= 8 else { return }
        var frame = [UInt8](repeating: 0, count: 13) // type + 4-byte length + 8-byte payload
        frame[0] = 0x04
        frame[1] = 0x00
        frame[2] = 0x00
        frame[3] = 0x00
        frame[4] = 0x08
        for i in 0..<8 { frame[5 + i] = payload[i] }
        connection.send(content: Data(frame), completion: .contentProcessed { _ in })
    }

    private func isKeyframe(nal: [UInt8]) -> Bool {
        guard nal.count > 0 else { return false }
        let nalType = nal[0] & 0x1F
        return nalType == 5 // H.264 IDR
    }

    private func _sendControl(maxEdge: Int, bitrateMbps: Int, fps: Int) {
        guard !stopped, !failed, connectionReady, let connection else { return }
        var payload = [UInt8](repeating: 0, count: 6)
        payload[0] = UInt8((maxEdge >> 8) & 0xFF)
        payload[1] = UInt8(maxEdge & 0xFF)
        payload[2] = UInt8((bitrateMbps >> 8) & 0xFF)
        payload[3] = UInt8(bitrateMbps & 0xFF)
        payload[4] = UInt8((fps >> 8) & 0xFF)
        payload[5] = UInt8(fps & 0xFF)
        var frame = [UInt8](repeating: 0, count: 7)
        frame[0] = 0x02
        frame[1] = payload[0]
        frame[2] = payload[1]
        frame[3] = payload[2]
        frame[4] = payload[3]
        frame[5] = payload[4]
        frame[6] = payload[5]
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
        stopPingTimer()
        cancelDeadline()
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        connection?.cancel()
        connection = nil
        connectionReady = false
        authorized = false
        expectedToken = ""
        sessionId = ""
        frameSequence = 0
        streamBuffer.removeAll()
        authBuffer.removeAll()
        onAnswer = nil
        onConnectionFailed = nil
        onKeyframeRequest = nil
        onVideoFrame = nil
        onVideoBytes = nil
        onAudioConfig = nil
        onAudioFrame = nil
        onRttUpdated = nil
        onHeartbeat = nil
        onMediaPeer = nil
    }

    private static func remoteHost(of connection: NWConnection) -> String? {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        return "\(host)"
    }

    internal static func generateToken(minLength: Int) -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return token.count >= minLength ? token : nil
    }

    private static func isValidFingerprint(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }
    }

    private static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) {
            diff |= x ^ y
        }
        return diff == 0
    }

    private static func fingerprint(_ certificate: SecCertificate) -> String {
        let der = SecCertificateCopyData(certificate) as Data
        return CertificateStore.sha256Hex(der)
    }

    private static func peerFingerprint(_ connection: NWConnection) -> String? {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition)
                as? NWProtocolTLS.Metadata else { return nil }
        var result: String?
        _ = sec_protocol_metadata_access_peer_certificate_chain(tls.securityProtocolMetadata) { cert in
            if result == nil {
                result = Self.fingerprint(sec_certificate_copy_ref(cert).takeRetainedValue())
            }
        }
        return result
    }

    private static func readI64(_ bytes: [UInt8]) -> Int64 {
        guard bytes.count >= 8 else { return 0 }
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(bytes[i])
        }
        return Int64(bitPattern: value)
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
