import SwiftUI

@main
struct MirroringApp: App {
    var body: some Scene {
        WindowGroup {
            AppRoot {
                RootView()
            }
        }
        .defaultSize(width: 1040, height: 700)

        Window("Mirroring", id: "mirroring") {
            AppRoot {
                MirroringWindowView(state: .empty, onRetry: {})
            }
        }
        .defaultSize(width: 440, height: 760)
    }
}
