import Foundation
import Security
import WebRTC
import os

/// Owns the long-lived pairing, USB and session objects and wires the TLS
/// server to them once. Kept out of `App.init` so SwiftUI's `@StateObject`
/// returns the exact same instances to the views and to the server delegate.
final class AppServices: ObservableObject {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "AppServices")

    let pairingViewModel: PairingViewModel
    let usbManager: USBDeviceManager
    let sessionHandler: MirroringSessionHandler
    let serverPort: Int

    private(set) var tlsServer: TLSServer?
    @Published private(set) var serverReady = false
    @Published private(set) var serverError: String?

    init(
        port: Int = TLSServer.defaultPort,
        enableUSBDiscovery: Bool = true,
        enableServer: Bool = true,
        identity: SecIdentity? = CertificateStore.secIdentity,
        macDeviceId: String = CertificateStore.deviceId
    ) {
        let pairing = PairingViewModel()
        let handler = MirroringSessionHandler()
        let usb = USBDeviceManager(discoveryEnabled: enableUSBDiscovery)

        self.pairingViewModel = pairing
        self.sessionHandler = handler
        self.usbManager = usb
        self.serverPort = port

        handler.onAnswer = { [weak self] sessionId, sdp in
            self?.tlsServer?.broadcast(text: Self.sessionAnswer(sessionId: sessionId, sdp: sdp))
        }
        handler.onIceCandidate = { [weak self] sessionId, candidate in
            self?.tlsServer?.broadcast(text: Self.iceCandidate(sessionId: sessionId, candidate: candidate))
        }
        handler.onConnectionLost = { [weak handler] in
            DispatchQueue.main.async {
                handler?.receiverState = .lost
            }
        }
        handler.onReconnect = { [weak handler] in
            DispatchQueue.main.async {
                handler?.goIdle()
            }
        }

        pairing.setSessionHandler(handler)

        guard enableServer else { return }
        guard let identity else {
            os_log("AppServices: secIdentity is nil — cannot start signaling server",
                   log: Self.log, type: .error)
            self.serverError = "This Mac's certificate could not be loaded."
            return
        }

        let server = TLSServer()
        server.delegate = pairing
        pairing.link(tlsServer: server)
        server.onListenerStateChange = { [weak self] ready, error in
            if ready {
                self?.serverReady = true
                self?.serverError = nil
            } else {
                self?.serverError = error ?? "The signaling server could not start."
            }
        }

        do {
            try server.start(on: port, identity: identity, macDeviceId: macDeviceId)
            self.tlsServer = server
            os_log("AppServices: TLS server starting on port %{public}d, deviceId=%{public}@",
                   log: Self.log, type: .info, port, macDeviceId)
        } catch {
            self.serverError = String(describing: error)
            os_log("AppServices: failed to start signaling server: %{public}@",
                   log: Self.log, type: .error, String(describing: error))
        }
    }

    func stop() {
        tlsServer?.stop()
        tlsServer = nil
        usbManager.stopTracking()
    }

    var boundPort: UInt16 { tlsServer?.port ?? 0 }

    private static func sessionAnswer(sessionId: String, sdp: String) -> String {
        let body: [String: Any] = [
            "type": "session_answer",
            "version": 1,
            "device_id": CertificateStore.deviceId,
            "session_id": sessionId,
            "sdp": sdp,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    private static func iceCandidate(sessionId: String, candidate: RTCIceCandidate) -> String {
        let body: [String: Any] = [
            "type": "ice_candidate",
            "version": 1,
            "device_id": CertificateStore.deviceId,
            "session_id": sessionId,
            "candidate": candidate.sdp,
            "sdp_mid": candidate.sdpMid ?? "",
            "sdp_mline_index": candidate.sdpMLineIndex,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }
}
