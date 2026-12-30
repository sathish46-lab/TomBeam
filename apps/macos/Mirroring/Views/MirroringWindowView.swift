import SwiftUI
import os

struct MirroringWindowView: View {
    let state: MirroringWindowUiState
    let onRetry: () -> Void
    var onStop: () -> Void = {}
    @State private var controlsVisible = false
    @State private var showStats = false
    @State private var hudVisible = true
    @State private var hudHideTask: Task<Void, Never>? = nil
    @State private var hasSetWindowSize = false
    @Environment(\.palette) private var palette
    @Environment(MirroringSessionHandler.self) private var sessionHandler

    var body: some View {
        ZStack {
            background
            content
            if connectionLost {
                connectionLostOverlay
            }
            if isConnected {
                floatingHUD
                    .opacity(hudVisible ? 1 : 0)
                    .animation(.easeInOut(duration: 0.25), value: hudVisible)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .overlay(alignment: .bottom) {
            if controlsVisible, isConnected {
                bottomControls
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .onHover { hovering in
            if hovering { showHUD() }
            withAnimation(.easeInOut(duration: 0.15)) {
                controlsVisible = hovering
            }
        }
        .onTapGesture {
            showHUD()
        }
        .onChange(of: sessionHandler.videoAspectRatio) { _, newValue in
            if newValue > 0 {
                fitWindow()
            }
        }
        .onAppear {
            if sessionHandler.videoAspectRatio > 0 {
                fitWindow()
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
    private var floatingHUD: some View {
        VStack(spacing: 0) {
            HUDStatusPill()
            Spacer()
        }
        .padding(12)
    }

    @ViewBuilder
    private var connectionLostOverlay: some View {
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

    @ViewBuilder
    private var bottomControls: some View {
        VStack(spacing: 8) {
            controlButton(title: "Stop", systemImage: "stop.fill") {
                onStop()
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
                MetalRendererView(sessionHandler: sessionHandler)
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
            Color.black
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func showHUD() {
        hudHideTask?.cancel()
        hudVisible = true
        hudHideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000) // 4 s
            if !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.25)) {
                    hudVisible = false
                }
            }
        }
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
              sessionHandler.videoAspectRatio > 0,
              !hasSetWindowSize
        else { return }
        hasSetWindowSize = true
        // Defer setFrame so the window is fully initialized — calling it
        // synchronously here re-enters AppKit's resize handling and crashes.
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            let currentSize = window.frame.size
            let maxEdge = max(currentSize.width, currentSize.height)
            let targetW = maxEdge
            let targetH = maxEdge / sessionHandler.videoAspectRatio
            let newSize = CGSize(width: targetW, height: targetH)
            window.setFrame(NSRect(origin: window.frame.origin, size: newSize), display: true, animate: false)
        }
    }
}

/// Status pill: mode, resolution, FPS, bitrate, RTT.
private struct HUDStatusPill: View {
    @Environment(MirroringSessionHandler.self) private var sessionHandler
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            modeChip
            resolutionChip
            fpsChip
            bitrateChip
            rttChip
        }
        .font(.mirroringCaption.weight(.medium))
        .foregroundStyle(Color(hex: 0xE8EBF2))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color(hex: 0x0B0D12).opacity(0.75),
            in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
        )
    }

    @ViewBuilder
    private var modeChip: some View {
        switch sessionHandler.connectionMode {
        case .wifi:
            chip("Wi-Fi")
        case .usb:
            chip("USB")
        case .none:
            EmptyView()
        }
    }

    private func chip(_ label: String) -> some View {
        Text(label)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(hex: 0x35C48B).opacity(0.18), in: Capsule())
    }

    private var resolutionChip: some View {
        Text("\(Int(sessionHandler.videoSize.width))×\(Int(sessionHandler.videoSize.height))")
    }

    private var fpsChip: some View {
        Text("\(sessionHandler.framesPerSecond) fps")
    }

    private var bitrateChip: some View {
        Text(String(format: "%.1f Mbps", sessionHandler.debugStats.bitrateMbps))
    }

    private var rttChip: some View {
        Text("\(sessionHandler.debugStats.rttMs) ms")
    }
}

/// Renders decoded H.264 frames via Metal.
/// The handler is a plain stored property so frame/stat changes never trigger
/// an NSViewRepresentable update through SwiftUI.
struct MetalRendererView: NSViewRepresentable {
    let sessionHandler: MirroringSessionHandler

    func makeNSView(context: Context) -> MetalVideoDisplayView {
        let view = MetalVideoDisplayView()
        sessionHandler.setVideoSink(view)
        return view
    }

    func updateNSView(_ nsView: MetalVideoDisplayView, context: Context) {
        // Frames are enqueued via sessionHandler.setVideoSink().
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
            // Defer all setFrame calls so the window is fully initialized before
            // any frame/aspect-ratio changes. Calling setFrame synchronously here
            // re-enters AppKit's resize handling and crashes at launch.
            DispatchQueue.main.async { [weak self] in
                self?.apply(force: true)
            }
        }

        func apply(force: Bool = false) {
            guard let window else { return }
            guard let aspectRatio, aspectRatio.isFinite, aspectRatio > 0 else {
                appliedWindow = nil
                appliedAspectRatio = nil
                return
            }
            // Never touch window.setFrame() or window.contentAspectRatio here —
            // doing so during window setup or user resize re-enters AppKit's
            // resize handling and crashes. The Metal renderer handles aspect-fit
            // letterboxing within whatever window size the user chooses.
            appliedWindow = window
            appliedAspectRatio = aspectRatio
        }
    }
}

private let windowLog = OSLog(subsystem: "com.mirroring.macos", category: "MirroringWindow")
private let mirroringWindowFrameKey = "MirroringVideoWindowFrame"

private func fitWindowContent(_ window: NSWindow, aspectRatio: CGFloat) {
    guard aspectRatio.isFinite, aspectRatio > 0 else { return }
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame
    let maxWidth = max(240, (visible?.width ?? 1280) - 80)
    let maxHeight = max(240, (visible?.height ?? 900) - 80)

    if let saved = UserDefaults.standard.string(forKey: mirroringWindowFrameKey),
       !saved.isEmpty {
        let currentContent = window.contentRect(forFrameRect: window.frame).size
        var contentWidth = min(max(240, currentContent.width), maxWidth)
        var contentHeight = contentWidth / aspectRatio
        if contentHeight > maxHeight {
            contentHeight = maxHeight
            contentWidth = contentHeight * aspectRatio
        }
        var frame = window.frameRect(forContentRect: NSRect(
            x: 0, y: 0, width: contentWidth, height: contentHeight
        ))
        // Keep the user's current top-left origin, clamped to the visible screen.
        let currentTopY = window.frame.maxY
        frame.origin.x = window.frame.origin.x
        frame.origin.y = currentTopY - frame.height
        if let visible {
            frame.origin.x = min(max(visible.minX, frame.origin.x), max(visible.minX, visible.maxX - frame.width))
            frame.origin.y = min(max(visible.minY, frame.origin.y), max(visible.minY, visible.maxY - frame.height))
        }
        window.setFrame(frame, display: true)
        os_log("MirroringWindowView: kept user origin with aspect %{public}.3f content=%{public}.0fx%{public}.0f",
               log: windowLog, type: .info, aspectRatio, contentWidth, contentHeight)
        return
    }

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

/// Persists and restores an NSWindow's frame (position + size) in UserDefaults.
struct WindowFramePersistence: NSViewRepresentable {
    let key: String

    func makeNSView(context: Context) -> NSView {
        let view = PersistenceView()
        view.key = key
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? PersistenceView)?.key = key
    }

    final class PersistenceView: NSView {
        var key: String = ""
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        deinit {
            tearDownObservers()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else {
                tearDownObservers()
                return
            }
            guard observedWindow !== window else { return }
            tearDownObservers()
            observedWindow = window
            // Restore saved window frame asynchronously so the window is fully
            // initialized before setFrame() — calling it synchronously here
            // re-enters AppKit's resize handling and crashes.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.restoreFrame(for: window)
            }

            let center = NotificationCenter.default
            let save: (Notification) -> Void = { [weak self, weak window] _ in
                guard let self, let window, !self.key.isEmpty else { return }
                UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: self.key)
            }
            observers.append(center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main, using: save))
            observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main, using: save))
        }

        private func restoreFrame(for window: NSWindow) {
            guard !key.isEmpty,
                  let saved = UserDefaults.standard.string(forKey: key),
                  !saved.isEmpty else { return }
            var rect = NSRectFromString(saved)
            guard rect.width >= 120, rect.height >= 120 else { return }
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                rect.size.width = min(rect.width, visible.width)
                rect.size.height = min(rect.height, visible.height)
                rect.origin.x = min(max(visible.minX, rect.origin.x), max(visible.minX, visible.maxX - rect.width))
                rect.origin.y = min(max(visible.minY, rect.origin.y), max(visible.minY, visible.maxY - rect.height))
            }
            window.setFrame(rect, display: true)
        }

        private func tearDownObservers() {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            observedWindow = nil
        }
    }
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
