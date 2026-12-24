import SwiftUI
import os
import WebRTC
import Network

/// Handles incoming screen-share sessions from paired Android clients.
/// Delegates to MirroringSessionReceiver for WebRTC peer connection management.
final class MirroringSessionHandler: NSObject, ObservableObject {

    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")
    private static let testLog = OSLog(subsystem: "com.mirroring.macos", category: "TestState")

    var receiver: MirroringSessionReceiver?
    weak var videoView: RTCMTLNSVideoView?
    private let videoSizeObserver = VideoSizeObserver()

    /// Set callbacks for sending answer / ICE candidate back to the phone via TLS.
    var onAnswer: ((String, String) -> Void)?
    var onIceCandidate: ((String, RTCIceCandidate) -> Void)?
    var onStats: ((Int, Double, Int, Int) -> Void)? // fps, bitrateMbps, rttMs, framesPerSecond
    var onConnectionLost: (() -> Void)?
    var onReconnect: (() -> Void)?

    /// Session state machine: idle, connecting, receiving, lost.
    /// "receiving" is only entered after the first decoded frame is reported.
    @Published var receiverState: ReceiverState = .idle

    /// Frames decoded per second (from RTC stats).
    @Published var framesPerSecond = 0

    /// Increments per incoming session so the video renderer view is recreated
    /// cleanly instead of reusing a view from a dead session.
    @Published var sessionGeneration = 0

    /// Debug stats for overlay.
    @Published var debugStats = DebugStats(fps: 0, bitrateMbps: 0.0, rttMs: 0, framesPerSecond: 0)

    /// Video aspect ratio (width / height) of the remote stream, for window fit.
    @Published var videoAspectRatio: CGFloat = 9.0 / 16.0

    /// Actual decoded video size (WxH) from frames, not packets. 0x0 when idle.
    var videoSize: CGSize = .zero

    /// Media transport mode: wifi (WebRTC over network), usb (real USB media path),
    /// or none (idle). Not the signaling address.
    var connectionMode: ConnectionMode = .none

    /// Current session id (first 8 chars logged in TESTSTATE).
    var sessionId: String? = nil

    /// Monitors frame staleness: no frame for 3 s => lost.
    private var staleFrameTimer: Timer?

    /// Connecting timeout: no first frame within 10 s => lost.
    private var connectingTimeoutTimer: Timer?

    /// Monitors Wi-Fi reachability. When Wi-Fi returns, resets to idle so a
    /// new offer from the phone is accepted.
    private var pathMonitor: NWPathMonitor?
    private var pathMonitorQueue = DispatchQueue(label: "com.mirroring.macos.network")

    /// TESTSTATE log timer: fires every 1 s while the app runs.
    private var testStateTimer: Timer?

    /// Automatic reconnect retry state (tied to network, backoff, 2-minute cap).
    private var reconnectAttempts = 0
    private let maxReconnectAttempts = 0 // 0 = unlimited (network-tied)
    private var reconnectStartTime: Date? = nil
    private let maxReconnectTotalInterval: TimeInterval = 120 // 2 minutes
    private var reconnectTimer: Timer?

    /// Whether a frame has ever been decoded in the current session.
    private var hasReceivedFrame = false

    /// Wall-clock time (ms) of the last decoded frame, for 3 s staleness detection.
    private var lastFrameTimeMs: Int64 = 0

    enum ReceiverState: String, Equatable {
        case idle
        case connecting
        case receiving
        case lost
    }

    /// Media transport mode for TESTSTATE logging.
    enum ConnectionMode: String {
        case wifi
        case usb
        case none
    }

    override init() {
        super.init()
        videoSizeObserver.onSize = { [weak self] size in
            guard size.width > 0, size.height > 0 else { return }
            os_log("MirroringSessionHandler: video size %{public}.0fx%{public}.0f",
                   log: Self.log, type: .info, size.width, size.height)
            self?.setVideoAspectRatio(size.width / size.height)
            self?.videoSize = size
        }
        startStaleFrameMonitor()
        startPathMonitor()
        startTestStateTimer()
    }

    /// Monitors Wi-Fi reachability. When Wi-Fi returns, reset to idle so a new
    /// offer from the phone is accepted. The phone drives all offers.
    private func startPathMonitor() {
        pathMonitor = NWPathMonitor()
        pathMonitor?.pathUpdateHandler = { [weak self] path in
            guard path.usesInterfaceType(.wifi) else { return }
            if path.status == .satisfied {
                os_log("MirroringSessionHandler: Wi-Fi returned, resetting to idle",
                       log: Self.log, type: .info)
                DispatchQueue.main.async {
                    self?.goIdle()
                }
            }
        }
        pathMonitor?.start(queue: pathMonitorQueue)
    }

    deinit {
        pathMonitor?.cancel()
        stopTestStateTimer()
    }

    /// Called when a remote video track is added; updates the tracked aspect ratio.
    func setVideoAspectRatio(_ ratio: CGFloat) {
        guard ratio.isFinite, ratio > 0 else { return }
        DispatchQueue.main.async {
            self.videoAspectRatio = ratio
        }
    }

    func setVideoRenderer(_ view: RTCMTLNSVideoView) {
        self.videoView = view
        view.delegate = videoSizeObserver
        receiver?.setVideoRenderer(view)
    }

    /// Transition to receiving once the first frame is decoded.
    func markFrameReceived() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        lastFrameTimeMs = now
        guard !hasReceivedFrame else { return }
        hasReceivedFrame = true
        guard receiverState == .connecting else { return }
        stopConnectingTimeout()
        DispatchQueue.main.async {
            self.receiverState = .receiving
            os_log("MirroringSessionHandler: first frame received, state -> receiving",
                   log: Self.log, type: .info)
        }
    }

    /// Stop everything and go idle.
    func goIdle() {
        stopReconnectTimer()
        stopConnectingTimeout()
        receiver?.stop()
        receiver = nil
        videoView = nil
        hasReceivedFrame = false
        lastFrameTimeMs = 0
        framesPerSecond = 0
        connectionMode = .none
        sessionId = nil
        videoSize = .zero
        DispatchQueue.main.async {
            self.receiverState = .idle
            self.debugStats = DebugStats(fps: 0, bitrateMbps: 0.0, rttMs: 0, framesPerSecond: 0)
        }
        os_log("MirroringSessionHandler: session stopped, state -> idle",
               log: Self.log, type: .info)
    }

    /// Called by the TLS server when a session signaling message arrives.
    func handleSignalingMessage(_ text: String, from deviceId: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "session_offer":
            // Fully tear down the old receiver, PeerConnection, track and
            // renderer before creating a new one. Clear videoView so the new
            // renderer is bound from makeNSView, not a stored property.
            goIdle()
            connectionMode = .wifi
            sessionId = json["session_id"] as? String
            let newReceiver = makeReceiver()
            receiver = newReceiver
            DispatchQueue.main.async {
                self.sessionGeneration += 1
                self.receiverState = .connecting
                self.debugStats = DebugStats(fps: 0, bitrateMbps: 0.0, rttMs: 0, framesPerSecond: 0)
            }
            startConnectingTimeout()
            _ = newReceiver.handleSignalingMessage(text, from: deviceId)
        case "session_stopped", "connection_failed":
            goIdle()
        default:
            receiver?.handleSignalingMessage(text, from: deviceId)
        }
    }

    private func makeReceiver() -> MirroringSessionReceiver {
        let receiver = MirroringSessionReceiver()
        receiver.onAnswer = { [weak self] sessionId, sdp in
            self?.onAnswer?(sessionId, sdp)
        }
        receiver.onIceCandidate = { [weak self] sessionId, candidate in
            self?.onIceCandidate?(sessionId, candidate)
        }
        receiver.onStats = { [weak self] fps, bitrateMbps, rttMs, framesPerSecond in
            DispatchQueue.main.async {
                self?.debugStats = DebugStats(fps: fps, bitrateMbps: bitrateMbps, rttMs: rttMs, framesPerSecond: framesPerSecond)
                self?.framesPerSecond = framesPerSecond
            }
        }
        receiver.onFrameReceived = { [weak self] in
            self?.markFrameReceived()
        }
        receiver.onConnectionLost = { [weak self, weak receiver] in
            DispatchQueue.main.async {
                guard let self, self.receiver === receiver else { return }
                self.receiverState = .lost
                self.onConnectionLost?()
            }
        }
        receiver.onReconnect = { [weak self] in
            self?.scheduleReconnect()
        }
        receiver.onVideoTrackAdded = { track in
            os_log("MirroringSessionHandler: remote video track added", log: Self.log, type: .info)
            _ = track
        }
        return receiver
    }

    /// Stop everything and go idle.
    func stop() {
        goIdle()
    }

    /// Schedule an automatic reconnect with exponential backoff, capped at
    /// 2 minutes. After the cap, only a manual Reconnect button can restart.
    private func scheduleReconnect() {
        // If we've been retrying for more than 2 minutes, stop auto-retrying.
        if let start = reconnectStartTime,
           Date().timeIntervalSince(start) > maxReconnectTotalInterval {
            os_log("MirroringSessionHandler: reconnect budget (2 min) exhausted",
                   log: Self.log, type: .info)
            return
        }
        if reconnectStartTime == nil {
            reconnectStartTime = Date()
        }
        reconnectAttempts += 1
        let backoff = min(pow(2.0, Double(reconnectAttempts - 1)) * 2.0, 30.0)
        os_log("MirroringSessionHandler: scheduling reconnect attempt %{public}d (backoff %{public}.1fs)",
               log: Self.log, type: .info, reconnectAttempts, backoff)
        reconnectTimer?.invalidate()
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: backoff, repeats: false) { [weak self] _ in
            self?.onReconnect?()
        }
    }

    private func stopReconnectTimer() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        reconnectAttempts = 0
        reconnectStartTime = nil
    }

    /// Start the 10 s connecting timeout. If no first frame arrives within
    /// 10 s, transition to .lost.
    private func startConnectingTimeout() {
        stopConnectingTimeout()
        connectingTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
            guard let self, self.receiverState == .connecting else { return }
            os_log("MirroringSessionHandler: connecting timeout 10 s, state -> lost",
                   log: Self.log, type: .info)
            DispatchQueue.main.async {
                self.receiverState = .lost
                self.onConnectionLost?()
            }
        }
    }

    private func stopConnectingTimeout() {
        connectingTimeoutTimer?.invalidate()
        connectingTimeoutTimer = nil
    }

    // MARK: - TESTSTATE log timer

    /// Starts a 1-second timer that logs TESTSTATE while the app runs.
    /// Logs while idle and is cancelled only at teardown (deinit).
    private func startTestStateTimer() {
        stopTestStateTimer()
        testStateTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let sessionShort = self.sessionId.map { String($0.prefix(8)) } ?? "none"
            os_log("TESTSTATE state=%{public}@ mode=%{public}@ fps=%{public}d size=%{public}dx%{public}d session=%{public}@",
                   log: Self.testLog, type: .info,
                   self.receiverState.rawValue,
                   self.connectionMode.rawValue,
                   self.framesPerSecond,
                   Int(self.videoSize.width),
                   Int(self.videoSize.height),
                   sessionShort)
        }
    }

    private func stopTestStateTimer() {
        testStateTimer?.invalidate()
        testStateTimer = nil
    }

    // MARK: - Stale frame monitor

    /// Fires every 1 s. If no frame has been decoded for 3 s while in
    /// .receiving, transition to .lost.
    private func startStaleFrameMonitor() {
        stopStaleFrameMonitor()
        staleFrameTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkFrameStaleness()
        }
    }

    private func stopStaleFrameMonitor() {
        staleFrameTimer?.invalidate()
        staleFrameTimer = nil
    }

    private func checkFrameStaleness() {
        guard receiverState == .receiving else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard now - lastFrameTimeMs > 3000 else { return }
        os_log("MirroringSessionHandler: no frame for 3 s, state -> lost",
               log: Self.log, type: .info)
        DispatchQueue.main.async {
            self.receiverState = .lost
            self.onConnectionLost?()
        }
    }
}

private final class VideoSizeObserver: NSObject, RTCVideoViewDelegate {
    var onSize: ((CGSize) -> Void)?

    func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
        onSize?(size)
    }
}

struct MainWindowView: View {
    var body: some View {
        AppRoot {
            RootView()
        }
    }
}

/// Observes the shared session handler so the video window transitions as
/// soon as a phone starts or stops sharing.
struct MirroringWindowHost: View {
    @EnvironmentObject private var sessionHandler: MirroringSessionHandler

    var body: some View {
        AppRoot {
            MirroringWindowView(
                state: windowState,
                onRetry: {},
                onStop: { sessionHandler.stop() }
            )
        }
    }

    private var windowState: MirroringWindowUiState {
        switch sessionHandler.receiverState {
        case .connecting:
            return .connecting(peerName: "Android phone")
        case .receiving:
            return .receiving(
                peerName: "Android phone",
                aspectRatio: sessionHandler.videoAspectRatio,
                framesPerSecond: sessionHandler.framesPerSecond,
                stats: sessionHandler.debugStats
            )
        case .lost:
            return .lost(peerName: "Android phone")
        case .idle:
            return .empty
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowObservers: [NSObjectProtocol] = []

    override init() {
        super.init()
        if let bundleId = Bundle.main.bundleIdentifier {
            let stateDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("\(bundleId).savedState", isDirectory: true)
            try? FileManager.default.removeItem(at: stateDir)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [NSWindow.didBecomeMainNotification,
                                         NSWindow.didBecomeKeyNotification]
        for name in names {
            windowObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                (note.object as? NSWindow)?.isRestorable = false
            })
        }
        for window in NSApp.windows {
            window.isRestorable = false
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
    }
}

@main
struct MirroringApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var services = AppServices(
        enableServer: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    )

    var body: some Scene {
        WindowGroup {
            MainWindowView()
        }
        .defaultSize(width: 760, height: 520)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environmentObject(services.sessionHandler)

        Window("Mirroring", id: "mirroring") {
            MirroringWindowHost()
        }
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environmentObject(services.sessionHandler)
        .defaultSize(width: 900, height: 600)
        .defaultPosition(.center)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.automatic)

        Settings {
            AppRoot {
                SettingsView()
                    .frame(minWidth: 520, minHeight: 460)
            }
        }
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environmentObject(services.sessionHandler)
        .defaultSize(width: 560, height: 520)
        .defaultPosition(.center)
    }
}
