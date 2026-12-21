import SwiftUI

struct MirroringWindowView: View {
    let state: MirroringWindowUiState
    let onRetry: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
        .background(palette.background)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .empty:
            StateMessageView(
                systemImage: "play.rectangle",
                title: "No phone is mirroring",
                message: "When your Android phone starts sharing its screen, the video appears here at the phone's aspect ratio."
            )
        case .loading(let peerName):
            LoadingStateView(
                title: "Connecting to \(peerName)…",
                message: "Setting up a secure connection on your local network."
            )
        case .error(let message):
            StateMessageView(
                systemImage: "exclamationmark.triangle",
                title: "Couldn't start mirroring",
                message: message,
                iconColor: palette.errorText,
                primaryTitle: "Try again",
                primaryAction: onRetry
            )
        case .connected(let peerName, let aspectRatio, let stats):
            VideoSurfaceView(
                aspectRatio: aspectRatio,
                label: "From \(peerName)",
                stats: stats
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private let previewWindowStats = DebugStats(fps: 30, bitrateMbps: 6.0, rttMs: 12)

#Preview("Mirroring Window · Empty · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(state: .empty, onRetry: {})
    }
}

#Preview("Mirroring Window · Loading · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(state: .loading(peerName: "Example phone"), onRetry: {})
    }
}

#Preview("Mirroring Window · Error · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(
            state: .error("The connection didn't start. Check that your phone is online and try again."),
            onRetry: {}
        )
    }
}

#Preview("Mirroring Window · Connected · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(
            state: .connected(peerName: "Example phone", aspectRatio: 9.0 / 16.0, stats: previewWindowStats),
            onRetry: {}
        )
    }
}

#Preview("Mirroring Window · Connected · Light") {
    PreviewHost(dark: false, width: 420, height: 760) {
        MirroringWindowView(
            state: .connected(peerName: "Example phone", aspectRatio: 9.0 / 16.0, stats: previewWindowStats),
            onRetry: {}
        )
    }
}
