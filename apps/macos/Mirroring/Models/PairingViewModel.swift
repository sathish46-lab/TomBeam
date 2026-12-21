import Foundation
import SwiftUI

/// View model driving the Mac Pair screen. All pairing decisions (token
/// validity, expiry, lockout) are made here by the Mac's clock.
final class PairingViewModel: ObservableObject, TLSServer.Delegate {
    @Published private(set) var uiState: MacPairUiState = .empty
    @Published private(set) var activeCode: PairingCode?
    @Published private(set) var pairedDevices: [DeviceSummary] = []

    private let store = PairingStore()
    private let macName: String
    private weak var tlsServer: TLSServer?
    private var sessionHandler: MirroringSessionHandler?

    init(macName: String = Host.current().localizedName ?? "Mac") {
        self.macName = macName
    }

    /// Called by MirroringApp to link the TLS server so the view model can
    /// notify it when pairing codes become active/inactive.
    func link(tlsServer: TLSServer) {
        self.tlsServer = tlsServer
    }

    /// Set the session handler for WebRTC session messages.
    func setSessionHandler(_ handler: MirroringSessionHandler) {
        self.sessionHandler = handler
    }

    // MARK: - TLSServer.Delegate

    func server(_ server: TLSServer,
                didReceivePairRequest request: TLSServer.PairRequestPayload,
                complete: @escaping (Bool, String?) -> Void) {
        consume(token: request.token, deviceId: request.deviceId,
                deviceFingerprint: request.deviceCertFingerprint,
                deviceName: request.deviceName) { success, reason in
            complete(success, reason)
        }
    }

    /// Called by the TLS server when a `pair_request` arrives over the pinned
    /// connection. Runs on the main actor via the server callback.
    func consume(token: String, deviceId: String, deviceFingerprint: String, deviceName: String,
                 completion: @escaping (Bool, String?) -> Void = { _, _ in }) {
        switch store.consumeToken(token) {
        case .accepted:
            store.addPairedDevice(deviceId: deviceId, name: deviceName,
                                  platform: "android", fingerprint: deviceFingerprint)
            tlsServer?.addPairedDeviceFingerprint(deviceFingerprint)
            refreshPairedDevices()
            DispatchQueue.main.async { [weak self] in
                self?.onResult(success: true, reason: nil)
                completion(true, nil)
            }
        case .rejected(let reason, let nowLocked):
            let code: String
            switch reason {
            case .expired: code = "expired_token"
            case .locked: code = "too_many_attempts"
            case .unknown, .reused: code = "invalid_token"
            }
            DispatchQueue.main.async { [weak self] in
                if nowLocked {
                    self?.tlsServer?.pairingCodeInactive()
                    self?.onResult(success: false, reason: .locked)
                }
                completion(false, nowLocked ? "too_many_attempts" : code)
            }
        }
    }

    /// Called by the TLS server when a session message arrives from a paired client.
    func server(_ server: TLSServer,
                didReceiveSessionMessage text: String,
                from deviceId: String) {
        sessionHandler?.handleSignalingMessage(text, from: deviceId)
    }

    func generateCode() {
        uiState = .loading
        let token = store.generateToken()
        let expiresAt = Date().addingTimeInterval(60)
        let fields: [String: Any] = [
            "v": 1,
            "mac_device_id": CertificateStore.deviceId,
            "fingerprint_sha256": CertificateStore.fingerprintHex,
            "token": token,
            "expires_at": ISO8601DateFormatter().string(from: expiresAt),
        ]
        guard !CertificateStore.fingerprintHex.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let payload = String(data: data, encoding: .utf8) else {
            uiState = .error(.creationFailed)
            return
        }
        let code = PairingCode(payload: payload, expiresAt: expiresAt)
        activeCode = code
        uiState = .active(code)
        tlsServer?.pairingCodeBecameActive()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, self.activeCode?.payload == payload else { return }
            self.done()
        }
    }

    func newCode() {
        generateCode()
    }

    func onResult(success: Bool, reason: MacPairErrorKind?) {
        activeCode = nil
        if success {
            uiState = .connected
        } else {
            uiState = .error(reason ?? .creationFailed)
        }
    }

    func done() {
        activeCode = nil
        uiState = .empty
        tlsServer?.pairingCodeInactive()
    }

    var isLocked: Bool { store.isLocked() }

    func refreshPairedDevices() {
        let snapshot = store.pairedDevicesSnapshot
        pairedDevices = snapshot.values.map {
            DeviceSummary(id: $0.deviceId, name: $0.name, status: .paired)
        }
    }

    func unpair(deviceId: String) {
        guard let fingerprint = store.pairedDevicesSnapshot[deviceId]?.fingerprint else { return }
        _ = store.removePairedDevice(deviceId: deviceId)
        tlsServer?.removePairedDeviceFingerprint(fingerprint)
        refreshPairedDevices()
        if case .connected = uiState { uiState = .empty }
        activeCode = nil
        tlsServer?.pairingCodeInactive()
    }
}
