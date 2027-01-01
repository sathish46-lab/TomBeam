import CryptoKit
import Foundation
import Network
import os
import Security

/// Mutual-TLS WebSocket server. All mutable state lives on `queue`.
final class TLSServer {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "TLSServer")
    protocol Delegate: AnyObject {
        func server(_ server: TLSServer,
                    didReceivePairRequest payload: PairRequestPayload,
                    complete: @escaping (Bool, String?) -> Void)
        func server(_ server: TLSServer,
                    didReceiveSessionMessage text: String,
                    from deviceId: String,
                    remoteHost: String?)
    }

    struct PairRequestPayload {
        let deviceId: String
        let deviceName: String
        let platform: String
        let token: String
        /// Taken from the TLS handshake, never from JSON.
        let deviceCertFingerprint: String
    }

    struct SessionMessagePayload {
        let deviceId: String
        let text: String
    }

    weak var delegate: Delegate?

    /// Internal test hook: receives the same public rejection lines sent to os_log.
    var rejectionLogSink: ((String) -> Void)?

    /// Fixed port the signaling server listens on. A fixed port is required so
    /// `adb reverse tcp:<port> tcp:<port>` can tunnel an Android device over USB
    /// to `127.0.0.1:<port>` on this Mac without needing Wi-Fi discovery first.
    static let defaultPort: Int = AppVariant.tlsPort

    private let queue = DispatchQueue(label: "mirroring.tls-server")
    private let pairingLock = NSLock()
    private var _pairingActive = false
    private var listener: NWListener?
    private var macDeviceId = ""
    private var paired = Set<String>()
    private var connections: [ObjectIdentifier: (NWConnection, String)] = [:]

    /// Called on the main queue when the listener becomes ready or fails.
    var onListenerStateChange: ((Bool, String?) -> Void)?

    var port: UInt16 { listener?.port?.rawValue ?? 0 }

    /// Whether a pairing code is currently active (allows unknown client certs).
    var isPairingActive: Bool {
        pairingLock.lock()
        defer { pairingLock.unlock() }
        return _pairingActive
    }

    private func setPairingActive(_ active: Bool) {
        pairingLock.lock()
        _pairingActive = active
        pairingLock.unlock()
    }

    private func logRejection(_ reason: TLSServerRejectionReason,
                              fingerprint: String?,
                              detail: String? = nil,
                              type: OSLogType = .info) {
        let line = TLSServerRejectionLog.line(reason: reason, fingerprint: fingerprint, detail: detail)
        os_log("%{public}@", log: Self.log, type: type, line)
        rejectionLogSink?(line)
    }

    func start(on port: Int, identity: SecIdentity, macDeviceId: String) throws {
        os_log("TLSServer: start called on port %{public}d", log: Self.log, type: .info, port)
        guard let local = sec_identity_create(identity) else {
            os_log("TLSServer: sec_identity_create returned nil", log: Self.log, type: .error)
            throw TLSServerError.listenerCreationFailed
        }
        self.macDeviceId = macDeviceId

        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_local_identity(sec, local)
        sec_protocol_options_set_peer_authentication_required(sec, true)
        sec_protocol_options_set_verify_block(sec, { [weak self] _, trust, complete in
            let ref = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let self else { return complete(false) }
            guard let chain = SecTrustCopyCertificateChain(ref) as? [SecCertificate],
                  let leaf = chain.first else {
                self.logRejection(.noCertificate, fingerprint: nil, type: .error)
                return complete(false)
            }
            // Unknown certificates only get in while a pairing code is active.
            let fingerprint = Self.fingerprint(leaf)
            let accepted = self.isPairingActive || self.paired.contains(fingerprint)
            if !accepted {
                self.logRejection(.unpaired, fingerprint: fingerprint)
            }
            complete(accepted)
        }, queue)

        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = ClipboardLimits.maxMessageBytes

        let parameters = NWParameters(tls: tls)
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)

        let listener: NWListener
        if port == 0 {
            listener = try NWListener(using: parameters)
        } else {
            guard let raw = UInt16(exactly: port), let fixed = NWEndpoint.Port(rawValue: raw) else {
                os_log("TLSServer: invalid port %{public}d", log: Self.log, type: .error, port)
                throw TLSServerError.listenerCreationFailed
            }
            listener = try NWListener(using: parameters, on: fixed)
        }

        // Both the documented key and a short alias (DNS-SD discourages TXT keys
        // longer than 9 characters) carry the same value.
        listener.service = NWListener.Service(
            type: AppVariant.bonjourServiceType,
            txtRecord: NWTXTRecord([
                "mac_device_id": macDeviceId,
                "mac_id": macDeviceId,
            ]))
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error):
                os_log("TLSServer: listener failed: %{public}@",
                       log: Self.log, type: .error, String(describing: error))
                DispatchQueue.main.async {
                    self?.onListenerStateChange?(false, String(describing: error))
                }
            case .ready:
                os_log("TLSServer: listener ready", log: Self.log, type: .info)
                let boundPort = self?.port ?? 0
                DispatchQueue.main.async {
                    self?.onListenerStateChange?(true, nil)
                    os_log("TLSServer: listening on port %{public}d", log: Self.log, type: .info, boundPort)
                }
            default:
                break
            }
        }
        self.listener = listener
        listener.start(queue: queue)
        os_log("TLSServer: listener.start called", log: Self.log, type: .info)
    }

    func stop() {
        queue.async {
            self.connections.values.forEach { $0.0.cancel() }
            self.connections.removeAll()
            self.listener?.cancel()
            self.listener = nil
        }
    }

    func pairingCodeBecameActive() { setPairingActive(true) }
    func pairingCodeInactive() { setPairingActive(false) }

    func addPairedDeviceFingerprint(_ fingerprint: String) {
        queue.async { self.paired.insert(fingerprint.lowercased()) }
    }

    /// Unpair: forget the phone and close its open connections.
    func removePairedDeviceFingerprint(_ fingerprint: String) {
        queue.async {
            let target = fingerprint.lowercased()
            self.paired.remove(target)
            self.connections.values.filter { $0.1 == target }.forEach { $0.0.cancel() }
        }
    }

    private static func fingerprint(_ certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
            .map { String(format: "%02x", $0) }.joined()
    }

    private func peerFingerprint(_ connection: NWConnection) -> String? {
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

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                guard let print = self.peerFingerprint(connection) else {
                    self.logRejection(.peerFingerprintMissing, fingerprint: nil, type: .error)
                    return connection.cancel()
                }
                self.connections[id] = (connection, print)
                self.receive(on: connection, fingerprint: print)
            case .failed(let error):
                self.logRejection(.connectionFailed, fingerprint: self.peerFingerprint(connection),
                                  detail: String(describing: error), type: .error)
                connection.cancel()
            case .cancelled:
                self.connections[id] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection, fingerprint: String) {
        connection.receiveMessage { [weak self, weak connection] data, context, _, error in
            guard let self, let connection else { return }
            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            if let error {
                self.logRejection(.receiveFailed, fingerprint: fingerprint,
                                  detail: String(describing: error), type: .error)
                return connection.cancel()
            }
            guard let meta else {
                // No WebSocket metadata means the peer closed the connection.
                return connection.cancel()
            }
            if meta.opcode == .ping || meta.opcode == .pong {
                self.receive(on: connection, fingerprint: fingerprint)
                return
            }
            if meta.opcode == .close {
                connection.cancel()
                return
            }
            guard meta.opcode == .text else {
                self.logRejection(.nonTextFrame, fingerprint: fingerprint,
                                  detail: "opcode=\(String(describing: meta.opcode))")
                return connection.cancel()
            }
            guard let data, let text = String(data: data, encoding: .utf8) else {
                self.logRejection(.invalidText, fingerprint: fingerprint, type: .error)
                return connection.cancel()
            }
            let message: SignalingMessage
            do {
                message = try SignalingParser.parse(text)
            } catch {
                self.logRejection(.parseFailed, fingerprint: fingerprint,
                                  detail: String(describing: error), type: .error)
                if let sessionId = Self.extractSessionId(from: text) {
                    self.sendConnectionFailed(on: connection,
                                              sessionId: sessionId,
                                              code: "protocol_error",
                                              message: "Mac rejected the session request.",
                                              closeAfter: true)
                } else {
                    connection.cancel()
                }
                return
            }
            switch message {
            case .pairRequest(let request):
                // Pairing only allowed while a pairing code is active.
                guard self.isPairingActive else {
                    self.logRejection(.pairNoActiveCode, fingerprint: fingerprint)
                    return connection.cancel()
                }
                guard PairingViewModel.isValidDeviceIdentity(deviceId: request.deviceId,
                                                             fingerprint: fingerprint),
                      request.deviceCertFingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame else {
                    self.logRejection(.pairIdentityMismatch, fingerprint: fingerprint, type: .error)
                    return connection.cancel()
                }
                os_log("MirroringPair: pairRequest received", log: Self.log, type: .info)
                self.handle(PairRequestPayload(deviceId: request.deviceId,
                                               deviceName: request.deviceName,
                                               platform: request.platform,
                                               token: request.token,
                                               deviceCertFingerprint: fingerprint),
                            on: connection)
            case .sessionOffer, .sessionAnswer, .keyframeRequest, .sessionStarted, .sessionStopped, .connectionFailed, .clipboardSync, .clipboardChunk:
                // Session messages only from paired clients.
                guard self.paired.contains(fingerprint) else {
                    self.logRejection(.unpairedSession, fingerprint: fingerprint, type: .error)
                    if let sessionId = Self.sessionId(of: message) {
                        self.sendConnectionFailed(on: connection,
                                                  sessionId: sessionId,
                                                  code: "unpaired_device",
                                                  message: "Mac does not recognise this phone. Pair again.",
                                                  closeAfter: true)
                    } else {
                        connection.cancel()
                    }
                    return
                }
                self.delegate?.server(self, didReceiveSessionMessage: text,
                                      from: fingerprint, remoteHost: self.remoteHost(of: connection))
            default:
                self.logRejection(.unexpectedMessage, fingerprint: fingerprint,
                                  detail: Self.messageKind(of: message))
                return connection.cancel()
            }
            self.receive(on: connection, fingerprint: fingerprint)
        }
    }

    private static func extractSessionId(from text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionId = object["session_id"] as? String,
              sessionId.range(of: "^[A-Za-z0-9_-]{8,64}$", options: .regularExpression) != nil else {
            return nil
        }
        return sessionId
    }

    private static func sessionId(of message: SignalingMessage) -> String? {
        switch message {
        case .sessionOffer(let offer): return offer.sessionId
        case .sessionAnswer(let answer): return answer.sessionId
        case .keyframeRequest(let request): return request.sessionId
        case .sessionStarted(let started): return started.sessionId
        case .sessionStopped(let stopped): return stopped.sessionId
        case .connectionFailed(let failed): return failed.sessionId
        case .pairRequest, .pairResult: return nil
        case .clipboardSync(let sync): return sync.sessionId
        case .clipboardChunk(let chunk): return chunk.sessionId
        }
    }

    private static func messageKind(of message: SignalingMessage) -> String {
        switch message {
        case .pairRequest: return "pair_request"
        case .pairResult: return "pair_result"
        case .sessionOffer: return "session_offer"
        case .sessionAnswer: return "session_answer"
        case .keyframeRequest: return "keyframe_request"
        case .sessionStarted: return "session_started"
        case .sessionStopped: return "session_stopped"
        case .connectionFailed: return "connection_failed"
        case .clipboardSync: return "clipboard_sync"
        case .clipboardChunk: return "clipboard_chunk"
        }
    }

    private func sendConnectionFailed(on connection: NWConnection,
                                      sessionId: String,
                                      code: String,
                                      message: String,
                                      closeAfter: Bool) {
        let failure = ConnectionFailed(
            version: SignalingParser.version,
            deviceId: macDeviceId,
            sessionId: sessionId,
            code: code,
            message: message
        )
        guard let text = SignalingEncoder.encode(failure),
              let data = text.data(using: .utf8) else {
            connection.cancel()
            return
        }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "connection_failed", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true,
                        completion: .contentProcessed { _ in
            if closeAfter { connection.cancel() }
        })
    }

    private func remoteHost(of connection: NWConnection) -> String? {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        return "\(host)"
    }

    private func handle(_ payload: PairRequestPayload, on connection: NWConnection) {
        DispatchQueue.main.async {
            guard let delegate = self.delegate else {
                self.logRejection(.delegateMissing, fingerprint: payload.deviceCertFingerprint, type: .error)
                return connection.cancel()
            }
            delegate.server(self, didReceivePairRequest: payload) { success, reason in
                self.queue.async {
                    if success {
                        self.paired.insert(payload.deviceCertFingerprint.lowercased())
                        self.setPairingActive(false)
                    }
                    self.reply(to: connection, success: success, reason: reason,
                               fingerprint: payload.deviceCertFingerprint)
                }
            }
        }
    }

    private func reply(to connection: NWConnection, success: Bool, reason: String?, fingerprint: String) {
        var body: [String: Any] = [
            "type": "pair_result", "version": SignalingParser.version,
            "device_id": macDeviceId, "success": success,
        ]
        if success {
            body["mac_name"] = Host.current().localizedName ?? "Mac"
        } else {
            body["reason"] = reason ?? "invalid_token"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            self.logRejection(.pairReplyEncodeFailed, fingerprint: fingerprint, type: .error)
            return connection.cancel()
        }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "pair_result", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true,
                        completion: .contentProcessed { _ in })
    }

    /// Send a JSON text message only to the authenticated paired client.
    /// Returns how many matching connections the message was queued to.
    @discardableResult
    func send(text: String, to fingerprint: String) -> Int {
        guard let data = text.data(using: .utf8) else { return 0 }
        let target = fingerprint.lowercased()
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "session_reply", metadata: [meta])
        return queue.sync {
            let matching = self.connections.values.filter { $0.1 == target }
            os_log("TLSServer: send len=%{public}d to=%{public}@ matches=%{public}d",
                   log: Self.log, type: .info, data.count, String(target.prefix(8)), matching.count)
            matching.forEach { connection, _ in
                connection.send(content: data, contentContext: context, isComplete: true,
                                completion: .contentProcessed { error in
                                    if let error {
                                        os_log("TLSServer: send failed %{public}@",
                                               log: Self.log, type: .error, error.localizedDescription)
                                    } else {
                                        os_log("TLSServer: send completed len=%{public}d",
                                               log: Self.log, type: .info, data.count)
                                    }
                                })
            }
            return matching.count
        }
    }
}

enum TLSServerError: Error {
    case listenerCreationFailed
}