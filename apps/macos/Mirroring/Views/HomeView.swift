import SwiftUI

struct HomeView: View {
    let state: HomeUiState
    let onPair: () -> Void
    let onOpenMirroringWindow: () -> Void
    let onRetry: () -> Void
    let usbDevices: [USBDeviceManager.USBDevice]
    let reverseTunnelActive: Bool
    let wifiDeviceIds: Set<String>
    let identityChangedIds: Set<String>
    @Environment(\.palette) private var palette

    init(state: HomeUiState,
         onPair: @escaping () -> Void,
         onOpenMirroringWindow: @escaping () -> Void,
         onRetry: @escaping () -> Void,
         usbDevices: [USBDeviceManager.USBDevice] = [],
         reverseTunnelActive: Bool = false,
         wifiDeviceIds: Set<String> = [],
         identityChangedIds: Set<String> = []) {
        self.state = state
        self.onPair = onPair
        self.onOpenMirroringWindow = onOpenMirroringWindow
        self.onRetry = onRetry
        self.usbDevices = usbDevices
        self.reverseTunnelActive = reverseTunnelActive
        self.wifiDeviceIds = wifiDeviceIds
        self.identityChangedIds = identityChangedIds
    }

    var body: some View {
        PageLayout(
            subtitle: "Phones paired over Wi-Fi or connected by USB.",
            centersContent: centersContent
        ) {
            content
        }
    }

    private var pairedDevices: [DeviceSummary] {
        if case .connected(let devices) = state { return devices }
        return []
    }

    private var unmatchedUsbDevices: [USBDeviceManager.USBDevice] {
        usbDevices.filter { usbDevice in
            !pairedDevices.contains { paired in
                USBDeviceManager.isSameDevice(usbModel: usbDevice.model, pairedName: paired.name)
            }
        }
    }

    private var centersContent: Bool {
        switch state {
        case .loading, .error:
            return true
        case .empty, .connected:
            return pairedDevices.isEmpty && unmatchedUsbDevices.isEmpty
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            LoadingStateView(
                title: "Looking for devices…",
                message: "Checking your local network and USB for paired phones."
            )
        case .error:
            StateMessageView(
                systemImage: "exclamationmark.triangle",
                title: "Couldn't look for devices",
                message: "Local network access may be off. Allow Mirroring in System Settings › Privacy & Security › Local Network, then try again.",
                iconColor: palette.errorText,
                primaryTitle: "Try again",
                primaryAction: onRetry
            )
        case .empty, .connected:
            if pairedDevices.isEmpty && unmatchedUsbDevices.isEmpty {
                StateMessageView(
                    systemImage: "iphone",
                    title: "No devices yet",
                    message: "Pair your Android phone to start mirroring. Connect over Wi-Fi or USB.",
                    primaryTitle: "Pair a device",
                    primaryAction: onPair
                )
            } else {
                deviceLists
            }
        }
    }

    private var deviceLists: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !pairedDevices.isEmpty {
                sectionHeader(title: "Paired devices", systemImage: "iphone")
                LazyVStack(spacing: 12) {
                    ForEach(pairedDevices) { device in
                        let transports = transports(for: device)
                        let connected = !transports.isEmpty
                        let identityChanged = identityChangedIds.contains(device.id)
                        DeviceCardView(
                            name: device.name,
                            meta: "Android phone",
                            statusLabel: identityChanged
                                ? "Identity changed, pair again"
                                : (connected ? "Connected" : statusLabel(for: device.status)),
                            statusTone: (connected && !identityChanged) ? .success
                                : (device.status == .offline || device.status == .paired || identityChanged ? .neutral : .success),
                            actionTitle: "Open mirroring window",
                            action: onOpenMirroringWindow,
                            transports: transports
                        )
                    }
                }
            }

            if !unmatchedUsbDevices.isEmpty {
                sectionHeader(title: "USB devices", systemImage: "cable.connector")
                LazyVStack(spacing: 12) {
                    ForEach(unmatchedUsbDevices) { device in
                        DeviceCardView(
                            name: device.model ?? "Android phone",
                            meta: "USB • \(device.serial)",
                            statusLabel: usbStatusLabel(for: device),
                            statusTone: (device.state == .device && device.reverseTunnelActive) ? .success : .neutral,
                            actionTitle: device.state == .device ? "Open mirroring window" : nil,
                            action: onOpenMirroringWindow
                        )
                    }
                }
                usbTunnelStatus
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var usbTunnelStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "cable.connector")
                .foregroundStyle(reverseTunnelActive ? palette.success : palette.textSecondary)
            Text(reverseTunnelActive
                 ? "USB tunnel active on 127.0.0.1:\(USBDeviceManager.tunnelPort)"
                 : "USB tunnel not active yet")
                .font(.mirroringCaption)
                .foregroundStyle(palette.textSecondary)
            Spacer(minLength: 8)
        }
    }

    private func sectionHeader(title: String, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(palette.accent)
            Text(title)
                .font(.mirroringCaption.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
            Spacer(minLength: 8)
        }
    }

    private func statusLabel(for status: DeviceStatus) -> String {
        switch status {
        case .online:
            return "Online"
        case .connected:
            return "Connected"
        case .offline:
            return "Offline"
        case .paired:
            return "Paired"
        }
    }

    private func transports(for device: DeviceSummary) -> [String] {
        var result: [String] = []
        if wifiDeviceIds.contains(device.id.lowercased()) {
            result.append("Wi-Fi")
        }
        if usbDevices.contains(where: {
            $0.state == .device && USBDeviceManager.isSameDevice(usbModel: $0.model, pairedName: device.name)
        }) {
            result.append("USB")
        }
        return result
    }

    private func usbStatusLabel(for device: USBDeviceManager.USBDevice) -> String {
        switch device.state {
        case .device:
            return device.reverseTunnelActive ? "USB ready" : "Setting up USB…"
        case .unauthorized:
            return "Allow USB debugging"
        case .offline:
            return "Offline"
        case .unknown:
            return "Unknown state"
        }
    }
}

private let previewDevices: [DeviceSummary] = [
    DeviceSummary(id: "phone-1", name: "Example phone", status: .connected),
    DeviceSummary(id: "phone-2", name: "Work phone", status: .offline),
]

#Preview("Home · Empty · Dark") {
    PreviewHost {
        HomeView(state: .empty, onPair: {}, onOpenMirroringWindow: {}, onRetry: {})
    }
}

#Preview("Home · Loading · Dark") {
    PreviewHost {
        HomeView(state: .loading, onPair: {}, onOpenMirroringWindow: {}, onRetry: {})
    }
}

#Preview("Home · Error · Dark") {
    PreviewHost {
        HomeView(state: .error, onPair: {}, onOpenMirroringWindow: {}, onRetry: {})
    }
}

#Preview("Home · Connected · Dark") {
    PreviewHost {
        HomeView(state: .connected(previewDevices), onPair: {}, onOpenMirroringWindow: {}, onRetry: {})
    }
}

#Preview("Home · Connected · Light") {
    PreviewHost(dark: false) {
        HomeView(state: .connected(previewDevices), onPair: {}, onOpenMirroringWindow: {}, onRetry: {})
    }
}
