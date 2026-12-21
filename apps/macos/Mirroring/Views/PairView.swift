import SwiftUI

struct PairView: View {
    let state: MacPairUiState
    let onGenerate: () -> Void
    let onRetry: () -> Void
    let onDone: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Tokens.screenPadding)
        .padding(.vertical, Tokens.screenPadding)
        .background(palette.background)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .empty:
            StateMessageView(
                systemImage: "qrcode",
                title: "Pair a phone",
                message: "Show a QR code on this Mac, then scan it with the Mirroring app on your Android phone. The code works once and expires after 60 seconds.",
                primaryTitle: "Generate pairing code",
                primaryAction: onGenerate,
                footnote: "The code contains this Mac's certificate fingerprint and a one-time token."
            )
        case .loading:
            LoadingStateView(
                title: "Creating a secure pairing code…",
                message: "Preparing this Mac's certificate and a one-time token."
            )
        case .error(.creationFailed):
            StateMessageView(
                systemImage: "exclamationmark.triangle",
                title: "Couldn't create a pairing code",
                message: "Pairing isn't available right now. Try again.",
                iconColor: palette.errorText,
                primaryTitle: "Try again",
                primaryAction: onRetry
            )
        case .error(.locked):
            StateMessageView(
                systemImage: "lock",
                title: "Too many failed attempts",
                message: "Pairing is paused. Generate a new code to try again.",
                iconColor: palette.errorText,
                primaryTitle: "Generate a new code",
                primaryAction: onGenerate
            )
        case .connected:
            StateMessageView(
                systemImage: "checkmark.circle",
                title: "Phone paired",
                message: "You can now mirror with this phone over your local network.",
                iconColor: palette.success,
                primaryTitle: "Done",
                primaryAction: onDone
            )
        }
    }
}

#Preview("Pair · Empty · Dark") {
    PreviewHost {
        PairView(state: .empty, onGenerate: {}, onRetry: {}, onDone: {})
    }
}

#Preview("Pair · Loading · Dark") {
    PreviewHost {
        PairView(state: .loading, onGenerate: {}, onRetry: {}, onDone: {})
    }
}

#Preview("Pair · Error · Dark") {
    PreviewHost {
        PairView(state: .error(.creationFailed), onGenerate: {}, onRetry: {}, onDone: {})
    }
}

#Preview("Pair · Locked · Dark") {
    PreviewHost {
        PairView(state: .error(.locked), onGenerate: {}, onRetry: {}, onDone: {})
    }
}

#Preview("Pair · Connected · Dark") {
    PreviewHost {
        PairView(state: .connected, onGenerate: {}, onRetry: {}, onDone: {})
    }
}

#Preview("Pair · Empty · Light") {
    PreviewHost(dark: false) {
        PairView(state: .empty, onGenerate: {}, onRetry: {}, onDone: {})
    }
}
