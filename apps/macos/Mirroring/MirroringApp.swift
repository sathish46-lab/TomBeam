import SwiftUI

struct MainWindowView: View {
    var body: some View {
        AppRoot {
            RootView()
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
