import Foundation
import Security
import os

/// Owns the long-lived pairing, USB and session objects and wires the TLS
/// server to them once. Kept out of `App.init` so SwiftUI's `@StateObject`
/// returns the exact same instances to the views and to the server delegate.
final class AppServices: ObservableObject {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "AppServices")

    let pairingViewModel: PairingViewModel
    let usbManager: USBDeviceManager
    let sessionHandler: MirroringSessionHandler
    let phonePresence: PhonePresenceDiscovery
    let serverPort: Int

    private(set) var tlsServer: TLSServer?
    @Published private(set) var serverReady = false
    @Published private(set) var serverError: String?

    init(
        port: Int = TLSServer.defaultPort,
        enableUSBDiscovery: Bool = true,
        enableServer: Bool = true,
        enablePresenceDiscovery: Bool = false,
        identity: SecIdentity? = nil,
        macDeviceId: String? = nil
    ) {
        let serverEnabled = enableServer && !TestEnvironment.isRunningTests
        let usbDiscoveryEnabled = enableUSBDiscovery && !TestEnvironment.isRunningTests
        let presenceEnabled = enablePresenceDiscovery && !TestEnvironment.isRunningTests
        let pairing: PairingViewModel
        if serverEnabled {
            pairing = PairingViewModel(
                store: PairingStore(),
                macIdentity: .current
            )
        } else {
            pairing = PairingViewModel(
                store: PairingStore(persistence: InMemoryPairingPersistence()),
                macIdentity: PairingViewModel.MacIdentity(deviceId: "", fingerprint: "")
            )
        }
        let handler = MirroringSessionHandler()
        let usb = USBDeviceManager(discoveryEnabled: usbDiscoveryEnabled)
        let presence = PhonePresenceDiscovery(enabled: presenceEnabled)

        self.pairingViewModel = pairing
        self.sessionHandler = handler
        self.usbManager = usb
        self.phonePresence = presence
        self.serverPort = port

        handler.onAnswer = { [weak self] answer, peerFingerprint in
            guard let text = SignalingEncoder.encode(answer) else {
                os_log("AppServices: failed to encode session_answer", log: Self.log, type: .error)
                return
            }
            os_log("AppServices: MEDIA_STEP 2/8 answer encoded and sent session=%{public}@ port=%{public}d",
                   log: Self.log, type: .info, answer.sessionId, answer.mediaPort)
            self?.tlsServer?.send(text: text, to: peerFingerprint)
        }
        handler.onKeyframeRequest = { [weak self] request, peerFingerprint in
            guard let text = SignalingEncoder.encode(request) else { return }
            self?.tlsServer?.send(text: text, to: peerFingerprint)
        }
        handler.onConnectionFailed = { [weak self] failure, peerFingerprint in
            guard let text = SignalingEncoder.encode(failure) else { return }
            self?.tlsServer?.send(text: text, to: peerFingerprint)
        }
        handler.onConnectionLost = { [weak handler] in
            DispatchQueue.main.async {
                handler?.receiverState = .lost
            }
        }
        handler.onSendClipboard = { [weak self] text, fingerprint in
            self?.tlsServer?.send(text: text, to: fingerprint) ?? 0
        }
        handler.clipboardTargetResolver = { [weak pairing] in
            pairing?.primaryPairedFingerprint
        }

        pairing.setSessionHandler(handler)

        guard serverEnabled else { return }
        guard let identity = identity ?? CertificateStore.secIdentity else {
            os_log("AppServices: secIdentity is nil — cannot start signaling server",
                   log: Self.log, type: .error)
            self.serverError = "This Mac's certificate could not be loaded."
            return
        }
        let macDeviceId = macDeviceId ?? CertificateStore.deviceId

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
        phonePresence.stop()
    }

    func shutdown() {
        sessionHandler.shutdown()
        stop()
    }

    var boundPort: UInt16 { tlsServer?.port ?? 0 }
}
