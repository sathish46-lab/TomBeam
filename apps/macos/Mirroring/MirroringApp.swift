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
    /// Send a raw signaling JSON text to the paired peer over the control channel.
    var onSendClipboard: ((String) -> Void)?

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

    /// Rate limit: minimum interval between clipboard sends (ms).
    private let clipboardSendIntervalMs: Int64 = 500
    @ObservationIgnored private var lastClipboardSendMs: Int64 = 0

    /// Wall-clock time (ms) of the last decoded frame, for 3 s staleness detection.
    @ObservationIgnored private let frameTimestampLock = NSLock()
    @ObservationIgnored private var lastFrameTimeMs: Int64 = 0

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
        startStaleFrameMonitor()
        startPathMonitor()
        startTestStateTimer()
        startClipboardPoller()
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
            connectionMode = .none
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
        // Only accept from the paired pinned device.
        guard PairingViewModel.isValidDeviceIdentity(
            deviceId: sync.deviceId,
            fingerprint: peerFingerprint
        ) else {
            os_log("MirroringSessionHandler: clipboard_sync from unpaired peer",
                   log: Self.log, type: .error)
            return
        }
        pairedPeerFingerprint = peerFingerprint
        // Echo suppression: ignore if we recently applied this clip.
        guard !seenClipIds.contains(sync.clipId) else { return }
        let primaryHash = sync.formats.first?.sha256
        if primaryHash == lastRemoteClipHash { return }

        // Initialize transfer state.
        var chunksNeeded = [Int: [Int: Data]]() // formatIndex -> [index: data]
        var chunkHashes = [Int: [Int: String]]() // formatIndex -> [index: sha256]
        var formatSizes = [Int: Int]()
        var formatSha256 = [String: String]()
        for (i, fmt) in sync.formats.enumerated() {
            formatSizes[i] = fmt.size
            formatSha256[fmt.mime] = fmt.sha256
            if fmt.data != nil {
                chunksNeeded[i] = [0: fmt.data!]
                chunkHashes[i] = [0: fmt.sha256]
            }
        }
        clipboardTransfers[sync.clipId] = ClipboardTransferState(
            clipId: sync.clipId,
            formats: sync.formats,
            total: sync.totalChunks,
            receivedChunks: chunksNeeded,
            chunkHashes: chunkHashes,
            formatSizes: formatSizes,
            formatSha256: formatSha256
        )
        os_log("MirroringSessionHandler: clipboard_sync received clip_id=%{public}@ origin=%{public}@ formats=%{public}d",
               log: Self.log, type: .info, String(sync.clipId.prefix(8)), sync.origin, sync.formats.count)
    }

    private func handleClipboardChunk(_ chunk: ClipboardChunk, from peerFingerprint: String) {
        guard PairingViewModel.isValidDeviceIdentity(
            deviceId: chunk.deviceId,
            fingerprint: peerFingerprint
        ) else { return }
        guard var transfer = clipboardTransfers[chunk.clipId] else { return }
        // Verify chunk hash.
        let computed = Data(chunk.data).sha256Hex()
        guard computed == chunk.sha256 else {
            os_log("MirroringSessionHandler: clipboard_chunk hash mismatch clip_id=%{public}@",
                   log: Self.log, type: .error, String(chunk.clipId.prefix(8)))
            clipboardTransfers.removeValue(forKey: chunk.clipId)
            return
        }
        transfer.receivedChunks[chunk.formatIndex, default: [:]][chunk.index] = chunk.data
        transfer.chunkHashes[chunk.formatIndex, default: [:]][chunk.index] = chunk.sha256

        // Check if all chunks for all formats are received.
        var allComplete = true
        for (i, fmt) in transfer.formats.enumerated() {
            if fmt.data == nil {
                let received = transfer.receivedChunks[i] ?? [:]
                guard received.count == transfer.total else { allComplete = false; break }
            }
        }
        guard allComplete else {
            clipboardTransfers[chunk.clipId] = transfer
            return
        }

        // All chunks received: verify full-payload hash per format, then apply.
        var finalData = [Int: Data]()
        for (i, fmt) in transfer.formats.enumerated() {
            if let inline = fmt.data {
                finalData[i] = inline
            } else {
                let received = transfer.receivedChunks[i] ?? [:]
                var assembled = Data()
                for idx in 0..<transfer.total {
                    guard let piece = received[idx] else { allComplete = false; break }
                    assembled.append(piece)
                }
                guard allComplete else { break }
                guard assembled.count == fmt.size else {
                    os_log("MirroringSessionHandler: clipboard size mismatch clip_id=%{public}@",
                           log: Self.log, type: .error, String(chunk.clipId.prefix(8)))
                    clipboardTransfers.removeValue(forKey: chunk.clipId)
                    return
                }
                guard assembled.sha256Hex() == fmt.sha256 else {
                    os_log("MirroringSessionHandler: clipboard full hash mismatch clip_id=%{public}@",
                           log: Self.log, type: .error, String(chunk.clipId.prefix(8)))
                    clipboardTransfers.removeValue(forKey: chunk.clipId)
                    return
                }
                finalData[i] = assembled
            }
        }
        guard allComplete else { return }

        // Echo key = sha256 of primary flavor only.
        if let primaryData = finalData[0] {
            let primaryHash = primaryData.sha256Hex()
            lastRemoteClipHash = primaryHash
        }

        // Write to pasteboard.
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        for (i, fmt) in transfer.formats.enumerated() {
            guard let data = finalData[i] else { continue }
            if fmt.mime == "text/plain" {
                if let text = String(data: data, encoding: .utf8) {
                    pasteboard.setString(text, forType: .string)
                }
            } else if fmt.mime == "text/html" {
                pasteboard.setData(data, forType: NSPasteboard.PasteboardType(rawValue: "text/html"))
            } else if fmt.mime == "image/png" {
                pasteboard.setData(data, forType: .png)
            }
        }
        // Record the changeCount from clearContents() to suppress the local poll.
        seenClipIds.insert(chunk.clipId)
        lastRemoteClipHash = transfer.formats.first.map { $0.sha256 }
        clipboardPoller?.suppressedChangeCount = NSPasteboard.general.changeCount
        clipboardTransfers.removeValue(forKey: chunk.clipId)
        os_log("MirroringSessionHandler: clipboard applied clip_id=%{public}@",
               log: Self.log, type: .info, String(chunk.clipId.prefix(8)))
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

    /// Called by the poller when a local pasteboard change is detected.
    /// Applies echo suppression and rate limiting before sending.
    private func onLocalClipboardChange() {
        guard clipboardSendEnabled, let peerFingerprint = pairedPeerFingerprint else { return }
        guard PairingViewModel.isValidDeviceIdentity(
            deviceId: "", // deviceId not known here; fingerprint check suffices
            fingerprint: peerFingerprint
        ) else { return }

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

        // Send header first.
        guard let headerText = SignalingEncoder.encode(sync) else { return }
        onSendClipboard?(headerText)

        // Send chunks.
        for chunk in chunks {
            guard let chunkText = SignalingEncoder.encode(chunk) else { continue }
            onSendClipboard?(chunkText)
        }

        // Record sent clip for echo suppression.
        seenClipIds.insert(clipId)
        lastClipboardSendMs = now
        lastRemoteClipHash = primaryHash
        os_log("MirroringSessionHandler: clipboard sent clip_id=%{public}@ origin=%{public}@ chunks=%{public}d",
               log: Self.log, type: .info, String(clipId.prefix(8)), origin, chunks.count)
    }

    /// Toggle clipboard send/receive on this Mac. When first enabled, requests
    /// pasteboard access on macOS 26 if needed.
    func setClipboardEnabled(_ enabled: Bool) {
        clipboardSendEnabled = enabled
        clipboardPoller?.isEnabled = enabled
        if enabled {
            // Request pasteboard access by reading once.
            _ = readPasteboardSnapshot()
        }
    }

    var clipboardSendEnabled: Bool = false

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
    let total: Int
    /// formatIndex -> [chunkIndex: data]
    var receivedChunks: [Int: [Int: Data]]
    /// formatIndex -> [chunkIndex: sha256]
    var chunkHashes: [Int: [Int: String]]
    /// formatIndex -> expected size
    let formatSizes: [Int: Int]
    /// mime -> expected sha256
    let formatSha256: [String: String]
}

/// SHA-256 hex digest of Data.
private extension Data {
    func sha256Hex() -> String {
        SHA256.hash(data: self).compactMap { String(format: "%02x", $0) }.joined()
    }
}

struct MainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(MirroringSessionHandler.self) private var sessionHandler

    var body: some View {
        AppRoot {
            RootView()
        }
        .onChange(of: sessionHandler.receiverState) { _, newState in
            if newState == .connecting || newState == .receiving {
                openWindow(id: "mirroring")
            }
        }
        .onAppear {
            if sessionHandler.receiverState != .idle {
                openWindow(id: "mirroring")
            }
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
                .background(WindowFramePersistence(key: "MirroringMainWindowFrame"))
        }
        .defaultSize(width: 760, height: 520)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environment(services.sessionHandler)

        Window("Mirroring", id: "mirroring") {
            MirroringWindowHost()
                .background(WindowFramePersistence(key: "MirroringVideoWindowFrame"))
        }
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environment(services.sessionHandler)
        .defaultSize(width: 900, height: 600)
        .defaultPosition(.center)
        .windowStyle(.titleBar)
        .windowResizability(.automatic)

        Settings {
            AppRoot {
                SettingsView()
                    .frame(minWidth: 520, minHeight: 460)
            }
        }
        .environmentObject(services.pairingViewModel)
        .environmentObject(services.usbManager)
        .environment(services.sessionHandler)
        .defaultSize(width: 560, height: 520)
        .defaultPosition(.center)
    }
}
