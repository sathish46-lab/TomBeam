import AppKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var router: AppNavigationRouter
    @EnvironmentObject private var pairingViewModel: PairingViewModel
    @EnvironmentObject private var usbManager: USBDeviceManager
    @EnvironmentObject private var phonePresence: PhonePresenceDiscovery
    @Environment(\.openWindow) private var openWindow
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $router.selection)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
                .navigationTitle(currentPage.title)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 720, minHeight: 480)
        .background(palette.background)
    }

    private var currentPage: SidebarItem {
        router.selection ?? .devices
    }

    @ViewBuilder
    private var detail: some View {
        switch currentPage {
        case .devices:
            HomeView(
                state: .connected(pairingViewModel.pairedDevices),
                onPair: { router.selection = .pair },
                onOpenMirroringWindow: openMirroringWindow,
                onRetry: {},
                usbDevices: usbManager.devices,
                reverseTunnelActive: usbManager.reverseTunnelActive,
                wifiDeviceIds: phonePresence.presentDeviceIds,
                identityChangedIds: pairingViewModel.identityChangedDeviceIds
            )
        case .resolutions:
            ResolutionsView()
        case .pair:
            PairView(
                state: pairingViewModel.uiState,
                onGenerate: pairingViewModel.generateCode,
                onRetry: pairingViewModel.generateCode,
                onCancel: {
                    pairingViewModel.done()
                },
                onDone: {
                    pairingViewModel.done()
                    router.selection = .devices
                }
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
        PrivacySettings.openScreenRecording()
    }
}
