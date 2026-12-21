import AppKit
import SwiftUI

struct RootView: View {
    @State private var selection: SidebarItem? = .devices
    @Environment(\.openWindow) private var openWindow
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
        }
        .navigationSplitViewStyle(.balanced)
        .background(palette.background)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .devices {
        case .devices:
            HomeView(
                state: .empty,
                onPair: { selection = .pair },
                onOpenMirroringWindow: openMirroringWindow,
                onRetry: {}
            )
        case .pair:
            PairView(
                state: .empty,
                onGenerate: {},
                onRetry: {},
                onDone: { selection = .devices }
            )
        case .mirroring:
            MirroringView(
                state: .empty,
                onOpenMirroringWindow: openMirroringWindow,
                onOpenSettings: openScreenRecordingSettings,
                onRetry: {},
                onStop: {}
            )
        case .settings:
            SettingsView()
        }
    }

    private func openMirroringWindow() {
        openWindow(id: "mirroring")
    }

    private func openScreenRecordingSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
