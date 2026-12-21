import SwiftUI
import os

/// Handles incoming session messages from paired Android clients.
/// In Phase 2, this routes to the WebRTC receive pipeline.
enum MirroringSessionHandler {
    static func handleSessionMessage(_ text: String, from deviceId: String) {
        let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringApp")
        os_log("MirroringApp: session message from %{public}s: %{public}@", log: log, type: .info, deviceId, text)
    }
}

struct MainWindowView: View {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringApp")
    @StateObject private var pairingViewModel = PairingViewModel()
    @State private var tlsServer: TLSServer?
    @State private var serverStarted = false

    var body: some View {
        AppRoot {
            RootView()
        }
        .environmentObject(pairingViewModel)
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
        do {
            try server.start(on: 0, identity: identity, macDeviceId: CertificateStore.deviceId)
            self.tlsServer = server
            self.serverStarted = true
            os_log("MirroringApp: TLS server started on port %{public}d", log: Self.log, type: .info, server.port)
        } catch {
            os_log("MirroringApp: failed to start signaling server: %{public}@", log: Self.log, type: .error, String(describing: error))
        }
    }
}

@main
struct MirroringApp: App {
    var body: some Scene {
        WindowGroup {
            MainWindowView()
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
}
