import SwiftUI
import os
import WebRTC

/// Handles incoming screen-share sessions from paired Android clients.
/// Delegates to MirroringSessionReceiver for WebRTC peer connection management.
final class MirroringSessionHandler: NSObject, ObservableObject {

    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")

    private var receiver: MirroringSessionReceiver?
    private var videoView: RTCMTLNSVideoView?

    /// Set callbacks for sending answer / ICE candidate back to the phone via TLS.
    var onAnswer: ((String) -> Void)?
    var onIceCandidate: ((String) -> Void)?

    /// Whether a session is currently active.
    @Published var isReceiving = false

    func setVideoView(_ view: RTCMTLNSVideoView) {
        self.videoView = view
        receiver?.setVideoRenderer(view)
    }

    /// Called by the TLS server when a session signaling message arrives.
    func handleSignalingMessage(_ text: String, from deviceId: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        if type == "session_offer" {
            DispatchQueue.main.async {
                self.isReceiving = true
            }
        }

        if receiver == nil {
            receiver = MirroringSessionReceiver()
            if let view = videoView {
                receiver?.setVideoRenderer(view)
            }
            receiver?.onAnswer = { [weak self] sdp in
                self?.onAnswer?(sdp)
            }
            receiver?.onIceCandidate = { [weak self] candidate in
                self?.onIceCandidate?(candidate)
            }
            receiver?.onVideoTrackAdded = { track in
                os_log("MirroringSessionHandler: remote video track added", log: Self.log, type: .info)
            }
        }

        _ = receiver?.handleSignalingMessage(text, from: deviceId)
    }

    func stop() {
        receiver?.stop()
        receiver = nil
        DispatchQueue.main.async {
            self.isReceiving = false
        }
        os_log("MirroringSessionHandler: session stopped", log: Self.log, type: .info)
    }
}

struct MainWindowView: View {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringApp")
    @StateObject private var pairingViewModel = PairingViewModel()
    @State private var tlsServer: TLSServer?
    @State private var serverStarted = false
    let sessionHandler: MirroringSessionHandler

    init(sessionHandler: MirroringSessionHandler) {
        self.sessionHandler = sessionHandler
    }

    var body: some View {
        AppRoot {
            RootView()
        }
        .environmentObject(pairingViewModel)
        .environmentObject(sessionHandler)
        .task {
            await startServer()
        }
    }

    private func startServer() async {
        guard !serverStarted else { return }
        guard let identity = CertificateStore.secIdentity else {
            os_log("MirroringApp: secIdentity is nil — cannot start signaling server", log: Self.log, type: .error)
            return
        }
        os_log("MirroringApp: identity obtained, starting TLS server", log: Self.log, type: .info)
        let server = TLSServer()
        server.delegate = pairingViewModel
        pairingViewModel.link(tlsServer: server)
        pairingViewModel.setSessionHandler(sessionHandler)

        // Wire up answer/ICE callbacks to send back via TLS
        sessionHandler.onAnswer = { [weak server] sdp in
            guard let server = server else { return }
            os_log("MirroringApp: answer SDP generated, length=%{public}d", log: Self.log, type: .info, sdp.count)
            server.broadcast(text: buildPairResult(success: true, macName: Host.current().localizedName ?? "Mac", sdp: sdp))
        }
        sessionHandler.onIceCandidate = { [weak server] candidate in
            guard let server = server else { return }
            server.broadcast(text: buildIceCandidate(candidate: candidate))
        }

        do {
            try server.start(on: 0, identity: identity, macDeviceId: CertificateStore.deviceId)
            self.tlsServer = server
            self.serverStarted = true
            os_log("MirroringApp: TLS server started on port %{public}d", log: Self.log, type: .info, server.port)
        } catch {
            os_log("MirroringApp: failed to start signaling server: %{public}@", log: Self.log, type: .error, String(describing: error))
        }
    }

    private func buildPairResult(success: Bool, macName: String, sdp: String? = nil, reason: String? = nil) -> String {
        var body: [String: Any] = [
            "type": "pair_result",
            "version": 1,
            "device_id": CertificateStore.deviceId,
            "success": success,
        ]
        if success {
            body["mac_name"] = macName
            if let sdp = sdp {
                body["sdp"] = sdp
            }
        } else {
            body["reason"] = reason ?? "invalid_token"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    private func buildIceCandidate(candidate: String) -> String {
        var body: [String: Any] = [
            "type": "ice_candidate",
            "version": 1,
            "device_id": CertificateStore.deviceId,
            "candidate": candidate,
            "sdp_mid": "0",
            "sdp_mline_index": 0,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }
}

@main
struct MirroringApp: App {
    var body: some Scene {
        WindowGroup {
            MainWindowView(sessionHandler: sessionHandlerInApp)
        }
        .defaultSize(width: 760, height: 520)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)

        Window("Mirroring", id: "mirroring") {
            AppRoot {
                MirroringWindowView(state: .empty, onRetry: {})
                    .frame(minWidth: 280, minHeight: 280)
            }
        }
        .environmentObject(sessionHandlerInApp)
        .defaultSize(width: 420, height: 760)
        .defaultPosition(.center)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)

        Settings {
            AppRoot {
                SettingsView()
                    .frame(minWidth: 520, minHeight: 460)
            }
        }
        .defaultSize(width: 560, height: 520)
        .defaultPosition(.center)
    }

    @StateObject private var sessionHandlerInApp = MirroringSessionHandler()
}
