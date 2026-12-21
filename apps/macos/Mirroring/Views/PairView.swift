import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct PairView: View {
    let state: MacPairUiState
    let onGenerate: () -> Void
    let onRetry: () -> Void
    let onDone: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        PageLayout {
            content
        }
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
                footnote: "The code contains this Mac's certificate fingerprint and a one-time token.",
                phase: "Phase 1"
            )
        case .loading:
            LoadingStateView(
                title: "Creating a secure pairing code…",
                message: "Preparing this Mac's certificate and a one-time token."
            )
        case .active(let code):
            PairingCodeCard(code: code, onNewCode: onGenerate)
        case .error(.creationFailed):
            StateMessageView(
                systemImage: "exclamationmark.triangle",
                title: "Couldn't create a pairing code",
                message: "Pairing isn't available right now. Try again.",
                iconColor: palette.errorText,
                primaryTitle: "Try again",
                primaryAction: onRetry,
                phase: "Phase 1"
            )
        case .error(.locked):
            StateMessageView(
                systemImage: "lock",
                title: "Too many failed attempts",
                message: "Pairing is paused. Generate a new code to try again.",
                iconColor: palette.errorText,
                primaryTitle: "Generate a new code",
                primaryAction: onGenerate,
                phase: "Phase 1"
            )
        case .connected:
            StateMessageView(
                systemImage: "checkmark.circle",
                title: "Phone paired",
                message: "You can now mirror with this phone over your local network.",
                iconColor: palette.success,
                primaryTitle: "Done",
                primaryAction: onDone,
                phase: "Phase 1"
            )
        }
    }
}

private struct PairingCodeCard: View {
    let code: PairingCode
    let onNewCode: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        SurfaceCard {
            VStack(spacing: 16) {
                QRCodeView(payload: code.payload)
                    .frame(width: 240, height: 240)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(ceil(code.expiresAt.timeIntervalSince(context.date))))
                    Text(remaining > 0 ? "Expires in \(remaining) s" : "Code expired")
                        .font(.mirroringCaption.monospacedDigit())
                        .foregroundStyle(remaining > 0 ? palette.textSecondary : palette.errorText)
                }
                PrimaryButton(title: "New code", action: onNewCode, phase: "Phase 1")
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 360)
    }
}

private struct QRCodeView: View {
    let payload: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
                .fill(Color.white)
            if let image = qrImage(from: payload) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(16)
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 48))
                    .foregroundStyle(Color(hex: 0x0B0D12))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
                .strokeBorder(Color(hex: 0xDCE2ED), lineWidth: 1)
        )
        .accessibilityLabel("Pairing QR code")
    }

    private func qrImage(from payload: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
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

#Preview("Pair · Active code · Dark") {
    PreviewHost {
        PairView(
            state: .active(
                PairingCode(
                    payload: "mirroring://preview?token=example-preview-token",
                    expiresAt: Date().addingTimeInterval(60)
                )
            ),
            onGenerate: {},
            onRetry: {},
            onDone: {}
        )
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
