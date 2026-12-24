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

    /// Fixed port the signaling server listens on. A fixed port is required so
    /// `adb reverse tcp:<port> tcp:<port>` can tunnel an Android device over USB
    /// to `127.0.0.1:<port>` on this Mac without needing Wi-Fi discovery first.
    static let defaultPort: Int = 18080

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
            guard let self,
                  let chain = SecTrustCopyCertificateChain(ref) as? [SecCertificate],
                  let leaf = chain.first else { return complete(false) }
            // Unknown certificates only get in while a pairing code is active.
            complete(self.isPairingActive || self.paired.contains(Self.fingerprint(leaf)))
        }, queue)

        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 65_536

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
            type: "_mirroring._tcp",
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
                guard let print = self.peerFingerprint(connection) else { return connection.cancel() }
                self.connections[id] = (connection, print)
                self.receive(on: connection, fingerprint: print)
            case .failed:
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
            guard error == nil, meta?.opcode == .text, let data,
                  let text = String(data: data, encoding: .utf8),
                  let message = try? SignalingParser.parse(text) else {
                return connection.cancel()
            }
            switch message {
            case .pairRequest(let request):
                // Pairing only allowed while a pairing code is active.
                guard self.isPairingActive else {
                    os_log("MirroringPair: pairRequest rejected - no active pairing code",
                           log: Self.log, type: .info)
                    return connection.cancel()
                }
                guard PairingViewModel.isValidDeviceIdentity(deviceId: request.deviceId,
                                                             fingerprint: fingerprint),
                      request.deviceCertFingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame else {
                    os_log("MirroringPair: pairRequest rejected - identity does not match TLS certificate",
                           log: Self.log, type: .error)
                    return connection.cancel()
                }
                os_log("MirroringPair: pairRequest received", log: Self.log, type: .info)
                self.handle(PairRequestPayload(deviceId: request.deviceId,
                                               deviceName: request.deviceName,
                                               platform: request.platform,
                                               token: request.token,
                                               deviceCertFingerprint: fingerprint),
                            on: connection)
            case .sessionOffer, .sessionAnswer, .keyframeRequest, .sessionStarted, .sessionStopped, .connectionFailed:
                // Session messages only from paired clients.
                guard self.paired.contains(fingerprint) else {
                    return connection.cancel()
                }
                self.delegate?.server(self, didReceiveSessionMessage: text,
                                      from: fingerprint, remoteHost: self.remoteHost(of: connection))
            default:
                return connection.cancel()
            }
            self.receive(on: connection, fingerprint: fingerprint)
        }
    }

    private func remoteHost(of connection: NWConnection) -> String? {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        return "\(host)"
    }

    private func handle(_ payload: PairRequestPayload, on connection: NWConnection) {
        DispatchQueue.main.async {
            guard let delegate = self.delegate else { return connection.cancel() }
            delegate.server(self, didReceivePairRequest: payload) { success, reason in
                self.queue.async {
                    if success {
                        self.paired.insert(payload.deviceCertFingerprint.lowercased())
                        self.setPairingActive(false)
                    }
                    self.reply(to: connection, success: success, reason: reason)
                }
            }
        }
    }

    private func reply(to connection: NWConnection, success: Bool, reason: String?) {
        var body: [String: Any] = [
            "type": "pair_result", "version": SignalingParser.version,
            "device_id": macDeviceId, "success": success,
        ]
        if success {
            body["mac_name"] = Host.current().localizedName ?? "Mac"
        } else {
            body["reason"] = reason ?? "invalid_token"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "pair_result", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true,
                        completion: .contentProcessed { _ in })
    }

    /// Send a JSON text message to all connected paired clients.
    func broadcast(text: String) {
        guard let data = text.data(using: .utf8) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "broadcast", metadata: [meta])
        queue.async {
            self.connections.values.forEach { connection, _ in
                connection.send(content: data, contentContext: context, isComplete: true,
                                completion: .contentProcessed { _ in })
            }
        }
    }
}

enum TLSServerError: Error {
    case listenerCreationFailed
}