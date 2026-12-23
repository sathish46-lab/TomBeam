import SwiftUI
import WebRTC
import os

struct MirroringWindowView: View {
    let state: MirroringWindowUiState
    let onRetry: () -> Void
    var onStop: () -> Void = {}
    @State private var controlsVisible = false
    @State private var showStats = false
    @Environment(\.palette) private var palette
    @EnvironmentObject private var sessionHandler: MirroringSessionHandler

    var body: some View {
        ZStack {
            background
            content
            if connectionLost {
                VStack {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 40))
                            .foregroundStyle(palette.errorText)
                        Text("Connection lost")
                            .font(.headline)
                            .foregroundStyle(palette.text)
                        Text("The connection to your phone was lost. Start sharing again from your phone to reconnect.")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: 360)
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .background(WindowAspectRatioLock(aspectRatio: activeAspectRatio))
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
    }

    private var isConnected: Bool {
        sessionHandler.receiverState == .receiving
    }

    private var connectionLost: Bool {
        sessionHandler.receiverState == .lost
    }

    private var background: Color {
        isConnected ? .black : palette.background
    }

    private var activeAspectRatio: CGFloat? {
        guard case .receiving(_, let aspectRatio, _, _) = state else { return nil }
        return aspectRatio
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
        case .connecting(let peerName):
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
        case .receiving(let peerName, _, let framesPerSecond, let stats):
            ZStack {
                Color.black
                VideoRendererView()
                    .id(sessionHandler.sessionGeneration)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showStats {
                    VStack {
                        HStack {
                            Text("FPS: \(stats?.fps ?? 0)")
                            Spacer()
                            Text("Bitrate: \(String(format: "%.1f", stats?.bitrateMbps ?? 0)) Mbps")
                            Spacer()
                            Text("RTT: \(stats?.rttMs ?? 0)ms")
                            Spacer()
                            Text("Frames: \(framesPerSecond) fps")
                        }
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .padding(8)
                        .background(Color.black.opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: Tokens.radius))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Video from \(peerName)")
        case .lost(_):
            // The lost overlay is shown in the ZStack above; this branch
            // keeps the content area black so no stale frame is visible.
            Color.black
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            controlButton(title: "Stop", systemImage: "stop.fill") {
                onStop()
            }
            controlButton(title: "Fit", systemImage: "arrow.up.left.and.arrow.down.right") {
                fitWindow()
            }
            controlButton(title: showStats ? "Hide stats" : "Stats", systemImage: "chart.bar.fill") {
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
        .opacity(1.0)
    }

    private func fitWindow() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              sessionHandler.videoAspectRatio > 0
        else { return }
        window.contentAspectRatio = NSSize(width: sessionHandler.videoAspectRatio, height: 1)
        fitWindowContent(window, aspectRatio: sessionHandler.videoAspectRatio)
    }
}

/// Renders an RTCVideoTrack using RTCMTLNSVideoView.
struct VideoRendererView: NSViewRepresentable {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")

    @EnvironmentObject private var sessionHandler: MirroringSessionHandler

    func makeNSView(context: Context) -> RTCMTLNSVideoView {
        os_log("MirroringWindowView: VideoRendererView.makeNSView called", log: Self.log, type: .info)
        let view = RTCMTLNSVideoView()
        // Bind this renderer to the new track immediately; do not use a stored
        // property that may reference a view from a previous session.
        sessionHandler.setVideoRenderer(view)
        return view
    }

    func updateNSView(_ nsView: RTCMTLNSVideoView, context: Context) {
        // Video track is set via sessionHandler.setVideoRenderer()
    }
}

/// Keeps the video window at the stream's aspect ratio and refits it when the
/// stream dimensions change (for example when the phone rotates).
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
        private weak var appliedWindow: NSWindow?
        private var appliedAspectRatio: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply(force: true)
            DispatchQueue.main.async { [weak self] in
                self?.apply(force: true)
            }
        }

        func apply(force: Bool = false) {
            guard let window else { return }
            guard let aspectRatio, aspectRatio.isFinite, aspectRatio > 0 else {
                window.contentAspectRatio = .zero
                appliedWindow = nil
                appliedAspectRatio = nil
                return
            }
            window.contentAspectRatio = NSSize(width: aspectRatio, height: 1)
            let windowChanged = appliedWindow !== window
            let ratioChanged = appliedAspectRatio.map { abs($0 - aspectRatio) > 0.005 } ?? true
            guard force || windowChanged || ratioChanged else { return }
            appliedWindow = window
            appliedAspectRatio = aspectRatio
            fitWindowContent(window, aspectRatio: aspectRatio)
        }
    }
}

private let windowLog = OSLog(subsystem: "com.mirroring.macos", category: "MirroringWindow")

private func fitWindowContent(_ window: NSWindow, aspectRatio: CGFloat) {
    guard aspectRatio.isFinite, aspectRatio > 0 else { return }
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame
    let maxWidth = max(240, (visible?.width ?? 1280) - 80)
    let maxHeight = max(240, (visible?.height ?? 900) - 80)
    var contentWidth = maxWidth
    var contentHeight = contentWidth / aspectRatio
    if contentHeight > maxHeight {
        contentHeight = maxHeight
        contentWidth = contentHeight * aspectRatio
    }
    var frame = window.frameRect(forContentRect: NSRect(
        x: 0, y: 0, width: contentWidth, height: contentHeight
    ))
    if let visible {
        frame.origin.x = round(visible.midX - frame.width / 2)
        frame.origin.y = round(visible.midY - frame.height / 2)
    }
    window.setFrame(frame, display: true)
    os_log("MirroringWindowView: fit to aspect %{public}.3f content=%{public}.0fx%{public}.0f",
           log: windowLog, type: .info, aspectRatio, contentWidth, contentHeight)
}

private let previewWindowStats = DebugStats(fps: 30, bitrateMbps: 6.0, rttMs: 12, framesPerSecond: 30)

#Preview("Mirroring Window · Empty · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(state: .empty, onRetry: {})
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

#Preview("Mirroring Window · Connecting · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(
            state: .connecting(peerName: "Example phone"),
            onRetry: {}
        )
    }
}

#Preview("Mirroring Window · Receiving · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(
            state: .receiving(peerName: "Example phone", aspectRatio: 9.0 / 16.0, framesPerSecond: 30, stats: previewWindowStats),
            onRetry: {}
        )
    }
}

#Preview("Mirroring Window · Lost · Dark") {
    PreviewHost(width: 420, height: 760) {
        MirroringWindowView(
            state: .lost(peerName: "Example phone"),
            onRetry: {}
        )
    }
}

#Preview("Mirroring Window · Receiving · Light") {
    PreviewHost(dark: false, width: 420, height: 760) {
        MirroringWindowView(
            state: .receiving(peerName: "Example phone", aspectRatio: 9.0 / 16.0, framesPerSecond: 30, stats: previewWindowStats),
            onRetry: {}
        )
    }
}
