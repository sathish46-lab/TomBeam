import Foundation
import SwiftUI

/// View model driving the Mac Pair screen. All pairing decisions (token
/// validity, expiry, lockout) are made here by the Mac's clock.
final class PairingViewModel: ObservableObject, TLSServer.Delegate {
    @Published private(set) var uiState: MacPairUiState = .empty
    @Published private(set) var activeCode: PairingCode?

    private let store = PairingStore()
    private let macName: String
    private weak var tlsServer: TLSServer?

    init(macName: String = Host.current().localizedName ?? "Mac") {
        self.macName = macName
    }

    /// Called by MirroringApp to link the TLS server so the view model can
    /// notify it when pairing codes become active/inactive.
    func link(tlsServer: TLSServer) {
        self.tlsServer = tlsServer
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
        let outcome = store.consumeToken(token)
        switch outcome {
        case .accepted:
            store.addPairedDevice(deviceId: deviceId, name: deviceName, platform: "android", fingerprint: deviceFingerprint)
            tlsServer?.addPairedDeviceFingerprint(deviceFingerprint)
            DispatchQueue.main.async { [weak self] in
                self?.onResult(success: true, reason: nil)
                completion(true, nil)
            }
        case .rejected(let reason, _):
            DispatchQueue.main.async { [weak self] in
                let kind: MacPairErrorKind
                switch reason {
                case .expired, .reused, .locked: kind = .locked
                case .unknown: kind = .creationFailed
                }
                self?.onResult(success: false, reason: kind)
                completion(false, kind == .locked ? "too_many_attempts" : "invalid_token")
            }
        }
    }

    func generateCode() {
        uiState = .loading
        let token = store.generateToken()
        let expiresAt = Date().addingTimeInterval(60)
        activeCode = PairingCode(payload: token, expiresAt: expiresAt)
        uiState = .active(PairingCode(payload: token, expiresAt: expiresAt))
        tlsServer?.pairingCodeBecameActive()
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
}
