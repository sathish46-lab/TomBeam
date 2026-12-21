import SwiftUI

struct HomeView: View {
    let state: HomeUiState
    let onPair: () -> Void
    let onOpenMirroringWindow: () -> Void
    let onRetry: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScreenHeader(
                title: "Devices",
                subtitle: "Paired phones on this network."
            )
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, Tokens.screenPadding)
        .padding(.vertical, Tokens.screenPadding)
        .background(palette.background)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .empty:
            StateMessageView(
                systemImage: "iphone",
                title: "No devices yet",
                message: "Pair your Android phone to start mirroring. Both devices need to be on the same Wi-Fi network.",
                primaryTitle: "Pair a device",
                primaryAction: onPair
            )
        case .loading:
            LoadingStateView(
                title: "Looking for devices…",
                message: "Checking your local network for paired phones."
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
        case .connected(let devices):
            connectedContent(devices: devices)
        }
    }

    @ViewBuilder
    private func connectedContent(devices: [DeviceSummary]) -> some View {
        if devices.isEmpty {
            StateMessageView(
                systemImage: "iphone",
                title: "No devices yet",
                message: "Pair your Android phone to start mirroring. Both devices need to be on the same Wi-Fi network.",
                primaryTitle: "Pair a device",
                primaryAction: onPair
            )
        } else {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 250), spacing: 16)],
                    alignment: .leading,
                    spacing: 16
                ) {
                    ForEach(devices) { device in
                        DeviceCardView(
                            name: device.name,
                            meta: "Android phone",
                            statusLabel: statusLabel(for: device.status),
                            statusTone: device.status == .offline ? .neutral : .success,
                            actionTitle: "Open mirroring window",
                            action: onOpenMirroringWindow
                        )
                    }
                }
                .padding(.top, 20)
                .padding(.bottom, 8)
            }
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
