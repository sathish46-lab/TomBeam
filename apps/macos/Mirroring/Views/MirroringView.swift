import SwiftUI

struct MirroringView: View {
    let state: MirroringUiState
    let onOpenMirroringWindow: () -> Void
    let onOpenSettings: () -> Void
    let onRetry: () -> Void
    let onStop: () -> Void
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sessionHandler: MirroringSessionHandler

    var body: some View {
        PageLayout(subtitle: "Session status and permissions for this Mac.") {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if sessionHandler.receiverState == .receiving {
            AnyView(receivingContent)
        } else {
            switch state {
            case .empty:
                AnyView(StateMessageView(
                    systemImage: "rectangle.on.rectangle",
                    title: "Not sharing",
                    message: "Choose a paired phone to share this Mac's screen. You'll see the Screen Recording permission state here.",
                    primaryTitle: "Open video window",
                    primaryAction: onOpenMirroringWindow,
                    phase: "Phase 2/3"
                ))
            case .loading:
                AnyView(LoadingStateView(
                    title: "Starting screen sharing…",
                    message: "Checking Screen Recording permission and connecting to your phone."
                ))
            case .error(.connectionFailed):
                AnyView(StateMessageView(
                    systemImage: "exclamationmark.triangle",
                    title: "Couldn't share this Mac's screen",
                    message: "Screen sharing didn't start. Check that your phone is online and try again.",
                    iconColor: palette.errorText,
                    primaryTitle: "Try again",
                    primaryAction: onRetry,
                    phase: "Phase 2/3"
                ))
            case .error(.screenRecordingDenied):
                AnyView(screenRecordingDeniedView)
            case .connected(let session):
                AnyView(connectedContent(session: session))
            }
        }
    }

    private var receivingContent: some View {
        VStack(spacing: 16) {
            SurfaceCard {
                VStack(alignment: .leading, spacing: 12) {
                    StatusBadgeView(label: "Receiving", tone: .success)
                    Text("Receiving from paired phone")
                        .font(.mirroringTitle)
                        .foregroundStyle(palette.text)
                    Text("The phone's screen opens in its own window.")
                        .font(.mirroringBody)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            PrimaryButton(title: "Show mirroring window", action: onOpenMirroringWindow)
        }
        .frame(maxWidth: 420)
    }

    private var screenRecordingDeniedView: some View {
        StateMessageView(
            systemImage: "lock.shield",
            title: "Screen Recording access is off",
            message: "macOS needs Screen Recording permission to share this Mac's screen. Open System Settings › Privacy & Security › Screen Recording, turn on Mirroring, then come back.",
            iconColor: palette.errorText,
            primaryTitle: "Open System Settings",
            primaryAction: onOpenSettings
        )
    }

    private func connectedContent(session: MirroringSession) -> some View {
        switch session.mode {
        case .sharingMac:
            if session.recordingPermission == .denied {
                AnyView(screenRecordingDeniedView)
            } else {
                AnyView(sharingStatus(session: session))
            }
        case .viewingPhone:
            AnyView(StateMessageView(
                systemImage: "iphone",
                title: "Receiving from \(session.peerName)",
                message: "The phone's screen opens in its own window and keeps the phone's aspect ratio.",
                iconColor: palette.success,
                primaryTitle: "Show mirroring window",
                primaryAction: onOpenMirroringWindow,
                phase: "Phase 2/3"
            ))
        }
    }

    private func sharingStatus(session: MirroringSession) -> some View {
        VStack(spacing: 16) {
            SurfaceCard {
                VStack(alignment: .leading, spacing: 12) {
                    StatusBadgeView(label: "Sharing", tone: .success)
                    Text("Sharing this Mac's screen")
                        .font(.mirroringTitle)
                        .foregroundStyle(palette.text)
                    Text("Your screen is visible on \(session.peerName).")
                        .font(.mirroringBody)
                        .foregroundStyle(palette.textSecondary)
                    permissionBadge(for: session.recordingPermission)
                }
            }
            PrimaryButton(title: "Stop sharing", action: onStop, phase: "Phase 2/3")
        }
        .frame(maxWidth: 420)
    }

    @ViewBuilder
    private func permissionBadge(for permission: ScreenRecordingPermission) -> some View {
        switch permission {
        case .granted:
            StatusBadgeView(label: "Screen Recording: Allowed", tone: .success)
        case .denied:
            StatusBadgeView(label: "Screen Recording: Off", tone: .neutral)
        case .notDetermined:
            StatusBadgeView(label: "Screen Recording: Not checked", tone: .neutral)
        }
    }
}

#Preview("Mirroring · Empty · Dark") {
    PreviewHost {
        MirroringView(state: .empty, onOpenMirroringWindow: {}, onOpenSettings: {}, onRetry: {}, onStop: {})
    }
}

#Preview("Mirroring · Loading · Dark") {
    PreviewHost {
        MirroringView(state: .loading, onOpenMirroringWindow: {}, onOpenSettings: {}, onRetry: {}, onStop: {})
    }
}

#Preview("Mirroring · Error · Dark") {
    PreviewHost {
        MirroringView(state: .error(.connectionFailed), onOpenMirroringWindow: {}, onOpenSettings: {}, onRetry: {}, onStop: {})
    }
}

#Preview("Mirroring · Permission denied · Dark") {
    PreviewHost {
        MirroringView(
            state: .connected(
                MirroringSession(mode: .sharingMac, peerName: "Example phone", recordingPermission: .denied)
            ),
            onOpenMirroringWindow: {},
            onOpenSettings: {},
            onRetry: {},
            onStop: {}
        )
    }
}

#Preview("Mirroring · Sharing · Dark") {
    PreviewHost {
        MirroringView(
            state: .connected(
                MirroringSession(mode: .sharingMac, peerName: "Example phone", recordingPermission: .granted)
            ),
            onOpenMirroringWindow: {},
            onOpenSettings: {},
            onRetry: {},
            onStop: {}
        )
    }
}

#Preview("Mirroring · Viewing · Dark") {
    PreviewHost {
        MirroringView(
            state: .connected(MirroringSession(mode: .viewingPhone, peerName: "Example phone")),
            onOpenMirroringWindow: {},
            onOpenSettings: {},
            onRetry: {},
            onStop: {}
        )
    }
}

#Preview("Mirroring · Sharing · Light") {
    PreviewHost(dark: false) {
        MirroringView(
            state: .connected(
                MirroringSession(mode: .sharingMac, peerName: "Example phone", recordingPermission: .granted)
            ),
            onOpenMirroringWindow: {},
            onOpenSettings: {},
            onRetry: {},
            onStop: {}
        )
    }
}
