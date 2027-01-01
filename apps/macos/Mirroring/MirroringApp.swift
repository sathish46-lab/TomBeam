import Observation
import SwiftUI
import os
import Network
import CryptoKit
import AppKit

/// Handles incoming screen-share sessions from paired Android clients.
/// Delegates to MirroringSessionReceiver for raw UDP/VideoToolbox media.
@Observable
final class MirroringSessionHandler {

    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")
    private static let testLog = OSLog(subsystem: "com.mirroring.macos", category: "TestState")

    var receiver: MirroringSessionReceiver?
    weak var videoSink: VideoSink?

    /// Callbacks for sending v3 signaling messages back to the authenticated phone via TLS.
    var onAnswer: ((SessionAnswer, String) -> Void)?
    var onKeyframeRequest: ((KeyframeRequest, String) -> Void)?
    var onConnectionFailed: ((ConnectionFailed, String) -> Void)?
    var onStats: ((Int, Double, Int, Int) -> Void)? // fps, bitrateMbps, rttMs, framesPerSecond
    var onConnectionLost: (() -> Void)?
    /// Send a raw clipboard signaling JSON text to the paired peer over the control channel.
    /// Returns how many matching connections accepted it (0 means not connected).
    var onSendClipboard: ((String, String) -> Int)?
    /// Resolves a paired phone fingerprint before any session or clipboard message has arrived.
    var clipboardTargetResolver: (() -> String?)?

    /// Session state machine: idle, connecting, receiving, lost.
    /// "receiving" is only entered after the first decoded frame is reported.
    var receiverState: ReceiverState = .idle

    /// Frames decoded per second, derived from the single stats publication.
    var framesPerSecond: Int { debugStats.framesPerSecond }

    /// Increments per incoming session so the video renderer view is recreated
    /// cleanly instead of reusing a view from a dead session.
    var sessionGeneration = 0

    /// Debug stats for overlay. Updated at most once per second.
    var debugStats = DebugStats(fps: 0, bitrateMbps: 0.0, rttMs: 0, framesPerSecond: 0)

    /// Video aspect ratio (width / height) of the remote stream, for window fit.
    /// Only changes on the first frame or when the stream dimensions change.
    var videoAspectRatio: CGFloat = 9.0 / 16.0

    /// Client-requested max edge (0 = Native), for the 0x02 control packet.
    var preferredMaxEdge: Int = 0

    /// Client-requested bitrate in Mbps, for the 0x02 control packet.
    var preferredBitrateMbps: Int = 6

    /// Client-requested frame rate, for the 0x02 control packet.
    var preferredFps: Int = 60

    /// Actual decoded video size (WxH) from frames, not packets. 0x0 when idle.
    var videoSize: CGSize = .zero

    /// Media transport mode: wifi (raw UDP), usb (not yet implemented), or none.
    /// Not the signaling address.
    var connectionMode: ConnectionMode = .none

    /// Media sub-transport within Wi-Fi: "tcp", "udp", or "none". For TESTSTATE logging.
    @ObservationIgnored var mediaTransport: String = "none"

    /// Current session id (first 8 chars logged in TESTSTATE).
    @ObservationIgnored var sessionId: String? = nil

    /// Fingerprint of the last paired peer that initiated a session.
    /// Used to route clipboard messages over the control channel.
    @ObservationIgnored var pairedPeerFingerprint: String? = nil

    /// Monitors frame staleness: no frame for 3 s => lost.
    @ObservationIgnored private var staleFrameTimer: Timer?

    /// Connecting timeout: no first frame within 10 s => lost.
    @ObservationIgnored private var connectingTimeoutTimer: Timer?

    /// Monitors Wi-Fi reachability. When Wi-Fi returns, resets to idle so a
    /// new offer from the phone is accepted.
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var pathMonitorQueue = DispatchQueue(label: "com.mirroring.macos.network")

    /// TESTSTATE log timer: fires every 1 s while the app runs.
    @ObservationIgnored private var testStateTimer: Timer?

    /// Whether a frame has ever been decoded in the current session.
    @ObservationIgnored private var hasReceivedFrame = false

    /// Clipboard echo suppression: clip_ids received from the peer are ignored
    /// if they reappear as local pasteboard changes.
    @ObservationIgnored private var seenClipIds = Set<String>()
    /// Echo key (sha256 of primary flavor) for the most recently applied remote clip.
    @ObservationIgnored private var lastRemoteClipHash: String?
    /// In-progress clipboard chunk reassembly, keyed by clip_id.
    @ObservationIgnored private var clipboardTransfers: [String: ClipboardTransferState] = [:]

    /// Clipboard poller for detecting local pasteboard changes.
    @ObservationIgnored private var clipboardPoller: ClipboardPoller?

    static let clipboardSendEnabledKey = "clipboard_send_enabled"
    static let clipboardReceiveEnabledKey = "clipboard_receive_enabled"

    /// Separate, default-off clipboard directions.
    @ObservationIgnored var clipboardSendEnabled: Bool = false
    @ObservationIgnored var clipboardReceiveEnabled: Bool = false

    /// User-visible clipboard sync status for Settings.
    var clipboardStatus: ClipboardStatus = .off

    enum ClipboardStatus: Equatable {
        case off
        case ready
        case notConnected
        case permissionDenied
        case permissionAsk
    }

    /// Rate limit: minimum interval between clipboard sends (ms).
    private let clipboardSendIntervalMs: Int64 = 500
    @ObservationIgnored private var lastClipboardSendMs: Int64 = 0

    /// Wall-clock time (ms) of the last decoded frame, for 3 s staleness detection.
    @ObservationIgnored private let frameTimestampLock = NSLock()
    @ObservationIgnored private var lastFrameTimeMs: Int64 = 0

    /// App Nap activity token. Held while either clipboard direction is enabled so
    /// the poller and TLS keepalive are not throttled when the Mac is idle.
    @ObservationIgnored var clipboardActivity: (any NSObjectProtocol)?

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

    init() {
        let defaults = UserDefaults.standard
        clipboardSendEnabled = defaults.bool(forKey: Self.clipboardSendEnabledKey)
        clipboardReceiveEnabled = defaults.bool(forKey: Self.clipboardReceiveEnabledKey)
        refreshClipboardStatus()
        guard !TestEnvironment.isRunningTests else { return }
        startStaleFrameMonitor()
        startPathMonitor()
        startTestStateTimer()
        startClipboardPoller()
        startSleepWakeMonitor()
        updateClipboardActivity(enabled: clipboardSendEnabled || clipboardReceiveEnabled)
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
        stopStaleFrameMonitor()
        stopConnectingTimeout()
        stopClipboardPoller()
        stopSleepWakeMonitor()
        endClipboardActivity()
    }

    func setVideoSink(_ sink: VideoSink) {
        videoSink = sink
        receiver?.setVideoSink(sink)
    }

    /// Send a 0x02 control packet (maxEdge, bitrateMbps, fps) to the Android encoder.
    func sendControl(maxEdge: Int, bitrateMbps: Int, fps: Int? = nil) {
        receiver?.sendControl(maxEdge: maxEdge, bitrateMbps: bitrateMbps, fps: fps ?? preferredFps)
    }

    /// Lightweight per-frame timestamp update. Safe to call off the main thread
    /// and deliberately does not publish any UI-observable state.
    func noteFrameDecoded() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        frameTimestampLock.lock()
        lastFrameTimeMs = now
        frameTimestampLock.unlock()
    }

    private func resetFrameTimestamp() {
        frameTimestampLock.lock()
        lastFrameTimeMs = 0
        frameTimestampLock.unlock()
    }

    private func currentFrameTimestamp() -> Int64 {
        frameTimestampLock.lock()
        defer { frameTimestampLock.unlock() }
        return lastFrameTimeMs
    }

    /// Called on the main thread only when a session's first frame arrives or
    /// the decoded dimensions change. Per-frame updates never touch SwiftUI.
    func markFrameReceived(size: CGSize) {
        noteFrameDecoded()
        if size.width > 0, size.height > 0 {
            if size != videoSize {
                videoSize = size
                let ratio = size.width / size.height
                if ratio.isFinite, ratio > 0, abs(ratio - videoAspectRatio) > 0.0001 {
                    videoAspectRatio = ratio
                }
            }
        }
        guard !hasReceivedFrame else { return }
        hasReceivedFrame = true
        guard receiverState == .connecting else { return }
        stopConnectingTimeout()
        receiverState = .receiving
        os_log("MirroringSessionHandler: first frame received, state -> receiving",
               log: Self.log, type: .info)
    }

    /// Stop everything and go idle.
    func goIdle() {
        stopConnectingTimeout()
        receiver?.stopAndWait()
        receiver = nil
        videoSink = nil
        hasReceivedFrame = false
        resetFrameTimestamp()
        if connectionMode != .none { connectionMode = .none }
        mediaTransport = "none"
        sessionId = nil
        if videoSize != .zero { videoSize = .zero }
        if receiverState != .idle { receiverState = .idle }
        let idleStats = DebugStats(fps: 0, bitrateMbps: 0.0, rttMs: 0, framesPerSecond: 0)
        if debugStats != idleStats { debugStats = idleStats }
        os_log("MirroringSessionHandler: session stopped, state -> idle",
               log: Self.log, type: .info)
    }

    /// Called by the TLS server when a session signaling message arrives.
    /// `peerFingerprint` comes from the authenticated signaling TLS handshake.
    func handleSignalingMessage(_ text: String, from peerFingerprint: String, remoteHost: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            self?.pairedPeerFingerprint = peerFingerprint
            self?.processSignalingMessage(text, peerFingerprint: peerFingerprint, remoteHost: remoteHost)
        }
    }

    private func processSignalingMessage(_ text: String,
                                         peerFingerprint: String,
                                         remoteHost: String?) {
        let message: SignalingMessage
        do {
            message = try SignalingParser.parse(text)
        } catch {
            os_log("MirroringSessionHandler: invalid signaling message: %{public}@",
                   log: Self.log, type: .error, String(describing: error))
            return
        }

        switch message {
        case .sessionOffer(let offer):
            goIdle()
            guard offer.direction == "android_to_mac" else {
                let failure = ConnectionFailed(
                    version: SignalingParser.version,
                    deviceId: CertificateStore.deviceId,
                    sessionId: offer.sessionId,
                    code: "negotiation_failed",
                    message: "Unsupported session direction."
                )
                onConnectionFailed?(failure, peerFingerprint)
                return
            }
            guard PairingViewModel.isValidDeviceIdentity(
                deviceId: offer.deviceId,
                fingerprint: peerFingerprint
            ) else {
                os_log("MirroringSessionHandler: offer device_id does not match authenticated certificate",
                       log: Self.log, type: .error)
                let failure = ConnectionFailed(
                    version: SignalingParser.version,
                    deviceId: CertificateStore.deviceId,
                    sessionId: offer.sessionId,
                    code: "negotiation_failed",
                    message: "Phone identity does not match its certificate."
                )
                onConnectionFailed?(failure, peerFingerprint)
                return
            }
            connectionMode = (offer.transport == "usb") ? .usb : .wifi
            mediaTransport = (offer.transport == "udp") ? "udp" : "tcp"
            sessionId = offer.sessionId
            pairedPeerFingerprint = peerFingerprint
            let newReceiver = makeReceiver(peerFingerprint: peerFingerprint)
            receiver = newReceiver
            sessionGeneration += 1
            receiverState = .connecting
            debugStats = DebugStats(fps: 0, bitrateMbps: 0.0, rttMs: 0, framesPerSecond: 0)
            startConnectingTimeout()
            newReceiver.start(offer: offer, remoteHost: remoteHost, peerFingerprint: peerFingerprint)
        case .sessionStopped(let stopped):
            os_log("MirroringSessionHandler: session stopped by peer session=%{public}@ reason=%{public}@",
                   log: Self.log, type: .info, stopped.sessionId, stopped.reason)
            if sessionId == nil || stopped.sessionId == sessionId {
                goIdle()
            }
        case .connectionFailed(let failed):
            os_log("MirroringSessionHandler: connection failed by peer code=%{public}@ message=%{public}@",
                   log: Self.log, type: .error, failed.code, failed.message)
            if sessionId == nil || failed.sessionId == sessionId {
                goIdle()
            }
        case .sessionStarted(let started):
            os_log("MirroringSessionHandler: session started by peer session=%{public}@",
                   log: Self.log, type: .info, started.sessionId)
        case .keyframeRequest:
            // Mac is the receiver in this direction; the phone requests nothing from us.
            break
        case .sessionAnswer, .pairRequest, .pairResult:
            break
        case .clipboardSync(let sync):
            handleClipboardSync(sync, from: peerFingerprint)
        case .clipboardChunk(let chunk):
            handleClipboardChunk(chunk, from: peerFingerprint)
        }
    }

    // MARK: - Clipboard receive

    private func handleClipboardSync(_ sync: ClipboardSync, from peerFingerprint: String) {
        guard clipboardReceiveEnabled else {
            os_log("MirroringSessionHandler: clipboard_sync ignored: receive disabled",
                   log: Self.log, type: .info)
            return
        }
        // Only accept from the paired pinned device.
        guard PairingViewModel.isValidDeviceIdentity(
            deviceId: sync.deviceId,
            fingerprint: peerFingerprint
        ) else {
            os_log("MirroringSessionHandler: clipboard_sync from unpaired peer",
                   log: Self.log, type: .error)
            return
        }
        guard sync.chunkCounts.count == sync.formats.count else {
            os_log("MirroringSessionHandler: clipboard_sync malformed chunk_counts",
                   log: Self.log, type: .error)
            return
        }
        pairedPeerFingerprint = peerFingerprint
        if clipboardStatus == .notConnected {
            refreshClipboardStatus()
        }
        // Echo suppression: ignore if we recently applied this clip.
        guard !seenClipIds.contains(sync.clipId) else { return }
        let primaryHash = sync.formats.first?.sha256
        if primaryHash == lastRemoteClipHash { return }

        // Initialize transfer state.
        var chunksNeeded = [Int: [Int: Data]]() // formatIndex -> [index: data]
        for (i, fmt) in sync.formats.enumerated() where fmt.data != nil {
            chunksNeeded[i] = [0: fmt.data!]
        }
        clipboardTransfers[sync.clipId] = ClipboardTransferState(
            clipId: sync.clipId,
            formats: sync.formats,
            chunkCounts: sync.chunkCounts,
            receivedChunks: chunksNeeded
        )
        os_log("MirroringSessionHandler: clipboard_sync received clip_id=%{public}@ origin=%{public}@ formats=%{public}d chunks=%{public}d",
               log: Self.log, type: .info, String(sync.clipId.prefix(8)), sync.origin,
               sync.formats.count, sync.chunkCounts.reduce(0, +))
        if sync.chunkCounts.allSatisfy({ $0 == 0 }) {
            finalizeClipboardTransfer(clipId: sync.clipId)
        }
    }

    private func handleClipboardChunk(_ chunk: ClipboardChunk, from peerFingerprint: String) {
        guard clipboardReceiveEnabled else { return }
        guard PairingViewModel.isValidDeviceIdentity(
            deviceId: chunk.deviceId,
            fingerprint: peerFingerprint
        ) else { return }
        guard var transfer = clipboardTransfers[chunk.clipId] else { return }
        guard chunk.formatIndex >= 0,
              chunk.formatIndex < transfer.formats.count,
              chunk.total == transfer.chunkCounts[chunk.formatIndex],
              chunk.index >= 0,
              chunk.index < chunk.total,
              transfer.formats[chunk.formatIndex].data == nil else {
            os_log("MirroringSessionHandler: clipboard_chunk invalid metadata clip_id=%{public}@ format=%{public}d index=%{public}d/%{public}d",
                   log: Self.log, type: .error, String(chunk.clipId.prefix(8)),
                   chunk.formatIndex, chunk.index, chunk.total)
            clipboardTransfers.removeValue(forKey: chunk.clipId)
            return
        }
        // Verify chunk hash.
        let computed = Data(chunk.data).sha256Hex()
        guard computed == chunk.sha256 else {
            os_log("MirroringSessionHandler: clipboard_chunk hash mismatch clip_id=%{public}@",
                   log: Self.log, type: .error, String(chunk.clipId.prefix(8)))
            clipboardTransfers.removeValue(forKey: chunk.clipId)
            return
        }
        transfer.receivedChunks[chunk.formatIndex, default: [:]][chunk.index] = chunk.data
        clipboardTransfers[chunk.clipId] = transfer
        finalizeClipboardTransfer(clipId: chunk.clipId)
    }

    private func finalizeClipboardTransfer(clipId: String) {
        guard let transfer = clipboardTransfers[clipId] else { return }
        var allComplete = true
        for (i, fmt) in transfer.formats.enumerated() where fmt.data == nil {
            let received = transfer.receivedChunks[i] ?? [:]
            guard received.count == transfer.chunkCounts[i] else { allComplete = false; break }
        }
        guard allComplete else { return }

        // Verify full-payload hashes per format, then apply.
        var finalData = [Int: Data]()
        for (i, fmt) in transfer.formats.enumerated() {
            if let inline = fmt.data {
                guard inline.sha256Hex() == fmt.sha256 else {
                    os_log("MirroringSessionHandler: clipboard inline hash mismatch clip_id=%{public}@",
                           log: Self.log, type: .error, String(clipId.prefix(8)))
                    clipboardTransfers.removeValue(forKey: clipId)
                    return
                }
                finalData[i] = inline
            } else {
                let received = transfer.receivedChunks[i] ?? [:]
                let expectedChunks = transfer.chunkCounts[i]
                var assembled = Data()
                for idx in 0..<expectedChunks {
                    guard let piece = received[idx] else { allComplete = false; break }
                    guard assembled.count + piece.count <= fmt.size else {
                        os_log("MirroringSessionHandler: clipboard size mismatch clip_id=%{public}@",
                               log: Self.log, type: .error, String(clipId.prefix(8)))
                        clipboardTransfers.removeValue(forKey: clipId)
                        return
                    }
                    assembled.append(piece)
                }
                guard allComplete else { break }
                guard assembled.count == fmt.size else {
                    os_log("MirroringSessionHandler: clipboard size mismatch clip_id=%{public}@",
                           log: Self.log, type: .error, String(clipId.prefix(8)))
                    clipboardTransfers.removeValue(forKey: clipId)
                    return
                }
                guard assembled.sha256Hex() == fmt.sha256 else {
                    os_log("MirroringSessionHandler: clipboard full hash mismatch clip_id=%{public}@",
                           log: Self.log, type: .error, String(clipId.prefix(8)))
                    clipboardTransfers.removeValue(forKey: clipId)
                    return
                }
                finalData[i] = assembled
            }
        }
        guard allComplete else { return }

        // Write canonical types to the pasteboard. Current-host-only keeps a
        // remote clipboard write from being synced to the user's other Apple
        // devices by Universal Clipboard.
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        for (i, fmt) in transfer.formats.enumerated() {
            guard let data = finalData[i] else { continue }
            switch fmt.mime {
            case "text/plain":
                pasteboard.setData(data, forType: .string)
            case "text/html":
                pasteboard.setData(data, forType: .html)
            case "image/png":
                pasteboard.setData(data, forType: .png)
            default:
                break
            }
        }
        // Record the changeCount from the remote write to suppress the local poll.
        seenClipIds.insert(clipId)
        lastRemoteClipHash = finalData[0]?.sha256Hex()
        clipboardPoller?.suppressedChangeCount = pasteboard.changeCount
        clipboardTransfers.removeValue(forKey: clipId)
        os_log("MirroringSessionHandler: clipboard applied clip_id=%{public}@ formats=%{public}d",
               log: Self.log, type: .info, String(clipId.prefix(8)), transfer.formats.count)
    }

    // MARK: - Clipboard send

    private func startClipboardPoller() {
        clipboardPoller = ClipboardPoller()
        clipboardPoller?.isEnabled = clipboardSendEnabled
        clipboardPoller?.onChange = { [weak self] in
            self?.onLocalClipboardChange()
        }
        clipboardPoller?.start()
    }

    private func stopClipboardPoller() {
        clipboardPoller?.stop()
        clipboardPoller = nil
    }

    // MARK: - Sleep/wake and App Nap

    private var sleepWakeObservers: [NSObjectProtocol] = []

    /// Registers for system sleep/wake notifications so the clipboard poller can
    /// be paused while the Mac sleeps and resumed when it wakes.
    private func startSleepWakeMonitor() {
        let center = NSWorkspace.shared.notificationCenter
        sleepWakeObservers.append(
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.handleWillSleep()
            }
        )
        sleepWakeObservers.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.handleDidWake()
            }
        )
    }

    private func stopSleepWakeMonitor() {
        let center = NSWorkspace.shared.notificationCenter
        sleepWakeObservers.forEach { center.removeObserver($0) }
        sleepWakeObservers.removeAll()
    }

    /// Called just before the Mac sleeps. Pause the clipboard poller so it does
    /// not run while the system is asleep.
    @objc private func handleWillSleep() {
        os_log("MirroringSessionHandler: Mac will sleep, pausing clipboard poller",
               log: Self.log, type: .info)
        stopClipboardPoller()
    }

    /// Called when the Mac wakes. Resume the clipboard poller if sending is still
    /// enabled so local pasteboard changes are detected again.
    @objc private func handleDidWake() {
        os_log("MirroringSessionHandler: Mac woke, resuming clipboard poller",
               log: Self.log, type: .info)
        if clipboardSendEnabled {
            startClipboardPoller()
        }
    }

    /// Begins or ends an App Nap activity so the clipboard poller and its TLS
    /// keepalive are not throttled while the Mac is idle. Holds
    /// `.userInitiatedAllowingIdleSystemSleep` so the Mac may still sleep, but
    /// timers and network keepalives are serviced.
    private func updateClipboardActivity(enabled: Bool) {
        if enabled {
            guard clipboardActivity == nil else { return }
            clipboardActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Mirroring clipboard sync"
            )
            os_log("MirroringSessionHandler: App Nap activity began",
                   log: Self.log, type: .info)
        } else {
            endClipboardActivity()
        }
    }

    private func endClipboardActivity() {
        guard let activity = clipboardActivity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        clipboardActivity = nil
        os_log("MirroringSessionHandler: App Nap activity ended",
               log: Self.log, type: .info)
    }

    /// Called by the poller when a local pasteboard change is detected.
    /// Applies echo suppression and rate limiting before sending.
    private func onLocalClipboardChange() {
        guard clipboardSendEnabled else { return }
        if currentPasteboardAccessStatus() == .denied {
            clipboardStatus = .permissionDenied
            os_log("MirroringSessionHandler: clipboard not sent: pasteboard access denied",
                   log: Self.log, type: .info)
            return
        }
        guard let peerFingerprint = pairedPeerFingerprint ?? clipboardTargetResolver?() else {
            clipboardStatus = .notConnected
            os_log("MirroringSessionHandler: clipboard not sent: no paired target",
                   log: Self.log, type: .info)
            return
        }

        // Rate limit.
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard now - lastClipboardSendMs >= clipboardSendIntervalMs else { return }

        guard let snapshot = readPasteboardSnapshot() else { return }
        let primaryHash = snapshot.formats.first?.sha256 ?? ""

        // Echo suppression: don't re-send what we just received remotely.
        if primaryHash == lastRemoteClipHash { return }

        let clipId = UUID().uuidString.lowercased()
        let origin = "macos"
        let (sync, chunks) = buildClipboardTransfer(
            clipId: clipId,
            origin: origin,
            deviceId: CertificateStore.deviceId,
            sessionId: sessionId,
            snapshot: snapshot
        )

        // Send header first, then chunks. Only record the clip as sent when
        // the signaling server actually matched a connected phone.
        guard let headerText = SignalingEncoder.encode(sync) else { return }
        let headerMatches = onSendClipboard?(headerText, peerFingerprint) ?? 0
        var sentChunks = 0
        if headerMatches > 0 {
            for chunk in chunks {
                guard let chunkText = SignalingEncoder.encode(chunk) else { continue }
                let matches = onSendClipboard?(chunkText, peerFingerprint) ?? 0
                if matches > 0 { sentChunks += 1 }
            }
        }
        guard headerMatches > 0, sentChunks == chunks.count else {
            clipboardStatus = .notConnected
            os_log("MirroringSessionHandler: clipboard not sent clip_id=%{public}@: not connected",
                   log: Self.log, type: .info, String(clipId.prefix(8)))
            return
        }

        // Record sent clip for echo suppression.
        seenClipIds.insert(clipId)
        lastClipboardSendMs = now
        lastRemoteClipHash = primaryHash
        refreshClipboardStatus()
        os_log("MirroringSessionHandler: clipboard sent clip_id=%{public}@ origin=%{public}@ formats=%{public}d chunks=%{public}d",
               log: Self.log, type: .info, String(clipId.prefix(8)), origin,
               sync.formats.count, chunks.count)
    }

    /// Recomputes the Settings status from the toggles and pasteboard access.
    func refreshClipboardStatus() {
        guard clipboardSendEnabled || clipboardReceiveEnabled else {
            clipboardStatus = .off
            return
        }
        if clipboardSendEnabled {
            switch currentPasteboardAccessStatus() {
            case .denied:
                clipboardStatus = .permissionDenied
                return
            case .ask:
                clipboardStatus = .permissionAsk
                return
            case .allowed, .unknown:
                break
            }
        }
        clipboardStatus = .ready
    }

    /// Toggle Mac-to-phone clipboard sending. When enabled, requests pasteboard
    /// access on macOS 15.4+ if needed.
    func setClipboardSendEnabled(_ enabled: Bool) {
        clipboardSendEnabled = enabled
        clipboardPoller?.isEnabled = enabled
        updateClipboardActivity(enabled: clipboardSendEnabled || clipboardReceiveEnabled)
        if enabled && !TestEnvironment.isRunningTests {
            _ = readPasteboardSnapshot()
        }
        refreshClipboardStatus()
    }

    /// Toggle phone-to-Mac clipboard receiving.
    func setClipboardReceiveEnabled(_ enabled: Bool) {
        clipboardReceiveEnabled = enabled
        updateClipboardActivity(enabled: clipboardSendEnabled || clipboardReceiveEnabled)
        if !enabled {
            clipboardTransfers.removeAll()
        }
        refreshClipboardStatus()
    }

    private func makeReceiver(peerFingerprint: String) -> MirroringSessionReceiver {
        let created = MirroringSessionReceiver()
        created.onAnswer = { [weak self] answer in
            self?.onAnswer?(answer, peerFingerprint)
        }
        created.onKeyframeRequest = { [weak self] request in
            self?.onKeyframeRequest?(request, peerFingerprint)
        }
        created.onConnectionFailed = { [weak self] failedSessionId, code, message in
            DispatchQueue.main.async {
                self?.handleReceiverFailure(
                    sessionId: failedSessionId,
                    peerFingerprint: peerFingerprint,
                    code: code,
                    message: message
                )
            }
        }
        created.onStats = { [weak self] fps, bitrateMbps, rttMs, framesPerSecond in
            DispatchQueue.main.async {
                guard let self else { return }
                let newStats = DebugStats(fps: fps, bitrateMbps: bitrateMbps, rttMs: rttMs, framesPerSecond: framesPerSecond)
                if self.debugStats != newStats {
                    self.debugStats = newStats
                }
            }
        }
        created.onDecodedFrame = { [weak self] size in
            DispatchQueue.main.async {
                self?.markFrameReceived(size: size)
            }
        }
        created.onFrameDecoded = { [weak self] in
            self?.noteFrameDecoded()
        }
        created.onHeartbeat = { [weak self] in
            self?.noteFrameDecoded()
        }
        created.onMediaPeer = { [weak self] host in
            DispatchQueue.main.async {
                self?.mediaPeerConnected(host: host)
            }
        }
        return created
    }

    private func mediaPeerConnected(host: String) {
        guard receiverState == .connecting || receiverState == .receiving else { return }
        let newMode = Self.connectionMode(forPeerHost: host)
        if connectionMode != newMode { connectionMode = newMode }
        os_log("MirroringSessionHandler: media peer connected host=%{public}@ mode=%{public}@",
               log: Self.log, type: .info, host, newMode.rawValue)
    }

    static func connectionMode(forPeerHost host: String) -> ConnectionMode {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "localhost" || normalized == "::1" ||
            normalized == "127.0.0.1" || normalized.hasPrefix("127.") ||
            normalized.hasPrefix("::ffff:127.") {
            return .usb
        }
        return .wifi
    }

    private func handleReceiverFailure(sessionId failedSessionId: String,
                                       peerFingerprint: String,
                                       code: String,
                                       message: String) {
        let failure = ConnectionFailed(
            version: SignalingParser.version,
            deviceId: CertificateStore.deviceId,
            sessionId: failedSessionId,
            code: code,
            message: message
        )
        onConnectionFailed?(failure, peerFingerprint)
        goIdle()
    }

    /// Stop everything and go idle.
    func stop() {
        goIdle()
    }

    /// Full teardown used when the app quits. Stops media/receiver state and
    /// invalidates the long-lived timers/monitors so nothing keeps running
    /// after termination.
    func shutdown() {
        stop()
        stopTestStateTimer()
        stopStaleFrameMonitor()
        pathMonitor?.cancel()
        pathMonitor = nil
        clipboardPoller?.stop()
        clipboardPoller = nil
    }

    /// Start the 10 s connecting timeout. If no first frame arrives within
    /// 10 s, transition to .lost.
    private func startConnectingTimeout() {
        stopConnectingTimeout()
        connectingTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
            guard let self, self.receiverState == .connecting else { return }
            os_log("MirroringSessionHandler: connecting timeout 10 s, state -> lost",
                   log: Self.log, type: .info)
            self.markLost()
        }
    }

    private func stopConnectingTimeout() {
        connectingTimeoutTimer?.invalidate()
        connectingTimeoutTimer = nil
    }

    private func markLost() {
        guard receiverState != .lost else { return }
        stopConnectingTimeout()
        receiver?.stopAndWait()
        receiver = nil
        videoSink = nil
        hasReceivedFrame = false
        resetFrameTimestamp()
        if connectionMode != .none { connectionMode = .none }
        mediaTransport = "none"
        let lostStats = DebugStats(fps: 0, bitrateMbps: 0.0, rttMs: 0, framesPerSecond: 0)
        if debugStats != lostStats { debugStats = lostStats }
        receiverState = .lost
        onConnectionLost?()
    }

    // MARK: - TESTSTATE log timer

    /// Starts a 1-second timer that logs TESTSTATE while the app runs.
    /// Logs while idle and is cancelled only at teardown (deinit).
    private func startTestStateTimer() {
        stopTestStateTimer()
        testStateTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let sessionShort = self.sessionId.map { String($0.prefix(8)) } ?? "none"
            os_log("TESTSTATE state=%{public}@ mode=%{public}@ media=%{public}@ fps=%{public}d size=%{public}dx%{public}d session=%{public}@",
                   log: Self.testLog, type: .info,
                   self.receiverState.rawValue,
                   self.connectionMode.rawValue,
                   self.mediaTransport,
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
        guard now - currentFrameTimestamp() > 3000 else { return }
        os_log("MirroringSessionHandler: no frame for 3 s, state -> lost",
               log: Self.log, type: .info)
        markLost()
    }
}

/// Tracks an in-progress clipboard chunk transfer, keyed by clip_id.
private struct ClipboardTransferState {
    let clipId: String
    let formats: [ClipboardFormat]
    /// Per-format expected chunk count; 0 for inline formats.
    let chunkCounts: [Int]
    /// formatIndex -> [chunkIndex: data]
    var receivedChunks: [Int: [Int: Data]]
}

/// SHA-256 hex digest of Data.
private extension Data {
    func sha256Hex() -> String {
        SHA256.hash(data: self).compactMap { String(format: "%02x", $0) }.joined()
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
    @Environment(MirroringSessionHandler.self) private var sessionHandler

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

extension Notification.Name {
    static let reopenMainWindow = Notification.Name("com.mirroring.macos.reopenMainWindow")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var services: AppServices?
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

    func applicationShouldTerminateAfterLastWindowClosed(_ application: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NotificationCenter.default.post(name: .reopenMainWindow, object: nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        services?.shutdown()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
    }
}

struct ReopenHandler: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        EmptyView()
            .onReceive(NotificationCenter.default.publisher(for: .reopenMainWindow)) { _ in
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

@main
struct MirroringApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    let services: AppServices
    @StateObject private var router = AppNavigationRouter()
    @StateObject private var updateChecker = UpdateChecker()

    init() {
        let enableServer = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        self.services = AppServices(
            enableServer: enableServer,
            enablePresenceDiscovery: enableServer
        )
        self.appDelegate.services = services
    }

    var body: some Scene {
        Window("\(AppVariant.displayName)", id: "main") {
            MainWindowView()
                .background(WindowFramePersistence(key: "MirroringMainWindowFrame"))
                .background(ReopenHandler())
        }
        .defaultSize(width: 760, height: 520)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environmentObject(services.phonePresence)
        .environmentObject(router)
        .environmentObject(updateChecker)
        .environment(services.sessionHandler)

        Window("\(AppVariant.displayName)", id: "mirroring") {
            MirroringWindowHost()
                .background(WindowFramePersistence(key: "MirroringVideoWindowFrame"))
        }
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environmentObject(services.phonePresence)
        .environmentObject(router)
        .environmentObject(updateChecker)
        .environment(services.sessionHandler)
        .defaultSize(width: 900, height: 600)
        .defaultPosition(.center)
        .windowStyle(.titleBar)
        .windowResizability(.automatic)

        MenuBarExtra {
            MenuBarMenu()
                .environmentObject(services.pairingViewModel)
                .environmentObject(services.usbManager)
                .environmentObject(services.phonePresence)
                .environmentObject(router)
                .environmentObject(updateChecker)
                .environment(services.sessionHandler)
        } label: {
            MenuBarLabel()
                .environmentObject(services.pairingViewModel)
                .environmentObject(services.usbManager)
                .environmentObject(services.phonePresence)
                .environmentObject(router)
                .environmentObject(updateChecker)
                .environment(services.sessionHandler)
                .background(
                    MenuBarLifecycleBridge()
                        .environmentObject(services.pairingViewModel)
                        .environmentObject(services.usbManager)
                        .environmentObject(services.phonePresence)
                        .environmentObject(router)
                        .environment(services.sessionHandler)
                )
        }
        .menuBarExtraStyle(.menu)

        Settings {
            AppRoot {
                SettingsView()
                    .frame(minWidth: 520, minHeight: 460)
            }
        }
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environmentObject(services.phonePresence)
        .environmentObject(updateChecker)
        .environment(services.sessionHandler)
        .defaultSize(width: 560, height: 520)
        .defaultPosition(.center)
    }
}
