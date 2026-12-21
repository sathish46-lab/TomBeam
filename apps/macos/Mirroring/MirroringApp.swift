import SwiftUI

struct MainWindowView: View {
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
        guard !serverStarted, let identity = CertificateStore.secIdentity else { return }
        let server = TLSServer()
        server.delegate = pairingViewModel
        pairingViewModel.link(tlsServer: server)
        do {
            try server.start(on: 0, identity: identity, macDeviceId: CertificateStore.deviceId)
            self.tlsServer = server
            self.serverStarted = true
        } catch {
            print("Failed to start signaling server: \(error)")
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
