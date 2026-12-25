import Foundation
import os
import SwiftUI

/// View model driving the Mac Pair screen. All pairing decisions (token
/// validity, expiry, lockout) are made here by the Mac's clock.
final class PairingViewModel: ObservableObject, TLSServer.Delegate {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "PairingViewModel")
    @Published private(set) var uiState: MacPairUiState = .empty
    @Published private(set) var activeCode: PairingCode?
    @Published private(set) var pairedDevices: [DeviceSummary] = []

    private let store: PairingStore
    private let macIdentity: MacIdentity
    private let macName: String
    private weak var tlsServer: TLSServer?
    private var sessionHandler: MirroringSessionHandler?

    init(macName: String = Host.current().localizedName ?? "Mac",
         store: PairingStore = PairingStore(),
         macIdentity: MacIdentity = .current) {
        self.macName = macName
        self.store = store
        self.macIdentity = macIdentity
    }

    /// Stable identity derived from the Mac's TLS certificate.
    struct MacIdentity {
        let deviceId: String
        let fingerprint: String

        static var current: MacIdentity {
            MacIdentity(deviceId: CertificateStore.deviceId,
                        fingerprint: CertificateStore.fingerprintHex)
        }
    }

    /// Called by MirroringApp to link the TLS server so the view model can
    /// notify it when pairing codes become active/inactive.
    func link(tlsServer: TLSServer) {
        self.tlsServer = tlsServer
        // Re-register devices paired in earlier runs so their mTLS client
        // certificates are accepted after an app restart.
        for device in store.pairedDevicesSnapshot.values {
            tlsServer.addPairedDeviceFingerprint(device.fingerprint)
        }
        refreshPairedDevices()
    }

    /// Set the session handler for raw-media session messages.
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
        // Pairing is QR-only with certificate pinning. A 9-digit manual check
        // code is refused; only a full 64-char token from a QR scan is accepted.
        let codeDigits = token.filter { $0.isNumber }
        let isCheckCode = codeDigits.count == 9 && token.allSatisfy { $0.isNumber || $0 == "-" }
        guard !isCheckCode else {
            os_log("MirroringPair: check-code pair_request refused (QR only)",
                   log: Self.log, type: .info)
            DispatchQueue.main.async {
                completion(false, "invalid_token")
            }
            return
        }
        os_log("MirroringPair: consume isCheckCode=%{public}d", log: Self.log, type: .info, isCheckCode ? 1 : 0)
        let fingerprint = deviceFingerprint.lowercased()
        guard fingerprint.count == 64,
              Self.isValidDeviceIdentity(deviceId: deviceId, fingerprint: fingerprint) else {
            DispatchQueue.main.async {
                completion(false, "invalid_token")
            }
            return
        }
        let outcome = store.consumeToken(token)
        switch outcome {
        case .accepted:
            store.addPairedDevice(deviceId: deviceId, name: deviceName,
                                  platform: "android", fingerprint: fingerprint)
            tlsServer?.addPairedDeviceFingerprint(fingerprint)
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
            os_log("MirroringPair: consume rejected reason=%{public}@ nowLocked=%{public}d", log: Self.log, type: .info, code, nowLocked ? 1 : 0)
            DispatchQueue.main.async { [weak self] in
                if nowLocked {
                    self?.tlsServer?.pairingCodeInactive()
                    self?.onResult(success: false, reason: .locked)
                }
                completion(false, nowLocked ? "too_many_attempts" : code)
            }
        }
    }

    /// The device id advertised by Android is the first 32 hex characters of
    /// its certificate fingerprint, and the TLS server already proved the
    /// handshake certificate matches. Keep the same check here as defence in
    /// depth so JSON can never claim another device's identity.
    static func isValidDeviceIdentity(deviceId: String, fingerprint: String) -> Bool {
        let id = deviceId.lowercased()
        let fp = fingerprint.lowercased()
        guard id.count == 32, fp.count == 64 else { return false }
        return id.allSatisfy { $0.isHexDigit } && fp.hasPrefix(id)
    }

    /// Called by the TLS server when a session message arrives from a paired client.
    func server(_ server: TLSServer,
                didReceiveSessionMessage text: String,
                from fingerprint: String,
                remoteHost: String?) {
        sessionHandler?.handleSignalingMessage(text, from: fingerprint, remoteHost: remoteHost)
    }

    func generateCode() {
        uiState = .loading
        let token = store.generateToken()
        let expiresAt = Date().addingTimeInterval(60)
        let fields: [String: Any] = [
            "v": 1,
            "mac_device_id": macIdentity.deviceId,
            "fingerprint_sha256": macIdentity.fingerprint,
            "token": token,
            "expires_at": ISO8601DateFormatter().string(from: expiresAt),
        ]
        guard !macIdentity.fingerprint.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let payload = String(data: data, encoding: .utf8) else {
            uiState = .error(.creationFailed)
            return
        }
        os_log("MirroringPair: generated pairing code", log: Self.log, type: .info)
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
        os_log("MirroringPair: paired devices=%{public}d", log: Self.log, type: .info, pairedDevices.count)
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
