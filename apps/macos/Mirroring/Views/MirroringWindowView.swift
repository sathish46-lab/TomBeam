import AppKit
import SwiftUI
import WebRTC

struct MirroringWindowView: View {
    let state: MirroringWindowUiState
    let onRetry: () -> Void
    var onStop: () -> Void = {}
    @State private var controlsVisible = false
    @State private var showStats = false
    @State private var videoView: RTCMTLNSVideoView?
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sessionHandler: MirroringSessionHandler

    var body: some View {
        ZStack {
            background
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .overlay(alignment: .bottom) {
            if controlsVisible, isConnected {
                VStack(spacing: 8) {
                    controls
                    PhaseNoticeView(text: "Available in Phase 2/3")
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                controlsVisible = hovering
            }
        }
        .background(WindowAspectRatioLock(aspectRatio: videoAspectRatio))
        .onAppear {
            if let view = videoView {
                sessionHandler.setVideoView(view)
            }
        }
    }

    private var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    private var videoAspectRatio: CGFloat? {
        if case .connected(_, let aspectRatio, _) = state {
            return aspectRatio
        }
        return nil
    }

    private var background: Color {
        isConnected ? .black : palette.background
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
            .padding(Tokens.screenPadding)
        case .loading(let peerName):
            LoadingStateView(
                title: "Connecting to \(peerName)…",
                message: "Setting up a secure connection on your local network."
            )
            .padding(Tokens.screenPadding)
        case .error(let message):
            StateMessageView(
                systemImage: "exclamationmark.triangle",
                title: "Couldn't start mirroring",
                message: message,
                iconColor: palette.errorText,
                primaryTitle: "Try again",
                primaryAction: onRetry
            )
            .padding(Tokens.screenPadding)
        case .connected(let peerName, let aspectRatio, let stats):
            ZStack {
                Color.black
                VideoRendererView(videoView: $videoView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Video from \(peerName)")
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            controlButton(title: "Stop", systemImage: "stop.fill", phase: "Phase 2/3") {
                onStop()
            }
            controlButton(title: "Fit", systemImage: "arrow.up.left.and.arrow.down.right", phase: "Phase 2/3") {
                fitWindow()
            }
            controlButton(title: showStats ? "Hide stats" : "Stats", systemImage: "chart.bar.fill", phase: "Phase 2/3") {
                showStats.toggle()
            }
        }
        .padding(6)
        .background(
            Color(hex: 0x0B0D12).opacity(0.82),
            in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
        )
        .padding(16)
    }

    private func controlButton(
        title: String,
        systemImage: String,
        phase: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.mirroringCaption.weight(.medium))
                .foregroundStyle(Color(hex: 0xE8EBF2))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(phase != nil)
        .opacity(phase == nil ? 1.0 : 0.5)
    }

    private func fitWindow() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let aspectRatio = videoAspectRatio,
              aspectRatio > 0
        else { return }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSScreen.main?.visibleFrame
        guard let visible else { return }
        let maxHeight = min(760, visible.height - 80)
        let height = max(240, maxHeight)
        let width = min(visible.width - 80, height * aspectRatio)
        window.setContentSize(NSSize(width: width, height: width / aspectRatio))
        window.center()
    }
}

/// Renders an RTCVideoTrack using RTCMTLNSVideoView.
struct VideoRendererView: NSViewRepresentable {
    @Binding var videoView: RTCMTLNSVideoView?

    func makeNSView(context: Context) -> RTCMTLNSVideoView {
        let view = RTCMTLNSVideoView()
        videoView = view
        return view
    }

    func updateNSView(_ nsView: RTCMTLNSVideoView, context: Context) {
        // Video track is set via sessionHandler.setVideoView()
    }
}

/// Keeps the video window at the stream's aspect ratio without changing its minimum size.
private struct WindowAspectRatioLock: NSViewRepresentable {
    let aspectRatio: CGFloat?

    func makeNSView(context: Context) -> NSView {
        let view = AspectView()
        view.aspectRatio = aspectRatio
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? AspectView else { return }
        view.aspectRatio = aspectRatio
        view.apply()
    }

    final class AspectView: NSView {
        var aspectRatio: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            DispatchQueue.main.async { [weak self] in
                self?.apply()
            }
        }

        func apply() {
            guard let window else { return }
            if let aspectRatio, aspectRatio > 0 {
                window.contentAspectRatio = NSSize(width: aspectRatio, height: 1)
            } else {
                window.contentAspectRatio = .zero
            }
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
