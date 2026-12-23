import WebRTC
import Foundation
import os

/// Handles incoming screen-share sessions from paired Android clients on the Mac.
/// Creates an RTCPeerConnection, processes SDP offer/answer and ICE candidates,
/// and renders the remote video track.
///
/// All mutable state and all WebRTC calls are serialized on `queue` so the
/// receiver is safe to start/stop repeatedly (stress test) and safe to call
/// from WebRTC's signaling/network threads.
final class MirroringSessionReceiver: NSObject, RTCPeerConnectionDelegate {

    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")

    /// Serializes every mutation of peer-connection state and every WebRTC call.
    private let queue = DispatchQueue(label: "com.mirroring.macos.receiver")
    private let queueKey = DispatchSpecificKey<Void>()

    private var peerConnection: RTCPeerConnection?
    private var pcFactory: RTCPeerConnectionFactory?
    private var videoTrack: RTCVideoTrack?
    private var videoRenderer: RTCMTLNSVideoView?
    private var sessionId: String?
    private var remoteDescriptionSet = false
    private var pendingRemoteCandidates: [RTCIceCandidate] = []
    private var isStopping = false

    // Stats collection for debug overlay
    private var statsTimer: DispatchSourceTimer?
    private var lastBytesReceived: Int64 = 0
    private var lastFramesDecoded: Int64 = 0
    private var lastStatsTimeMs: Int64 = 0
    private var lastRttMs: Int = 0

    var onVideoTrackAdded: ((RTCVideoTrack) -> Void)?
    var onAnswer: ((String, String) -> Void)?
    var onIceCandidate: ((String, RTCIceCandidate) -> Void)?
    var onStats: ((Int, Double, Int, Int) -> Void)? // fps, bitrateMbps, rttMs, framesPerSecond
    var onFrameReceived: (() -> Void)?
    var onConnectionLost: (() -> Void)?
    var onReconnect: (() -> Void)?

    override init() {
        super.init()
        queue.setSpecific(key: queueKey, value: ())
    }

    /// Set the view where remote video will be called from any thread.
    func setVideoRenderer(_ view: RTCMTLNSVideoView?) {
        queue.async { [weak self] in
            self?._setVideoRenderer(view)
        }
    }

    private func _setVideoRenderer(_ view: RTCMTLNSVideoView?) {
        if let old = videoRenderer, let track = videoTrack {
            track.remove(old)
        }
        videoRenderer = view
        if let track = videoTrack, let renderer = view {
            os_log("MirroringSessionReceiver: attaching existing video track to new renderer",
                   log: Self.log, type: .info)
            track.add(renderer)
        }
    }

    /// Called by the TLS server when a session signaling message arrives.
    func handleSignalingMessage(_ text: String, from deviceId: String) -> String? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            os_log("MirroringSessionReceiver: invalid JSON message", log: Self.log, type: .error)
            return nil
        }

        switch type {
        case "session_offer":
            return handleOffer(json: json)
        case "ice_candidate":
            handleIceCandidate(json: json)
            return nil
        case "session_stopped":
            os_log("MirroringSessionReceiver: session stopped by peer", log: Self.log, type: .info)
            stop()
            return nil
        case "connection_failed":
            os_log("MirroringSessionReceiver: connection failed from peer", log: Self.log, type: .error)
            stop()
            return nil
        default:
            os_log("MirroringSessionReceiver: unhandled message type %{public}@",
                   log: Self.log, type: .info, type)
            return nil
        }
    }

    // MARK: - Offer / Answer

    private func handleOffer(json: [String: Any]) -> String? {
        queue.async { [weak self] in
            self?._handleOffer(json: json)
        }
        return nil
    }

    private func _handleOffer(json: [String: Any]) {
        guard let sdpString = json["sdp"] as? String,
              let offerSessionId = json["session_id"] as? String,
              !offerSessionId.isEmpty else {
            os_log("MirroringSessionReceiver: invalid session_offer",
                   log: Self.log, type: .error)
            return
        }
        os_log("MirroringSessionReceiver: handling offer, session=%{public}@",
               log: Self.log, type: .info, offerSessionId)
        self.sessionId = offerSessionId
        self.remoteDescriptionSet = false
        self.isStopping = false
        self.pendingRemoteCandidates.removeAll()

        let sdp = RTCSessionDescription(type: .offer, sdp: sdpString)
        ensurePeerConnection()
        startStats()

        peerConnection?.setRemoteDescription(sdp, completionHandler: { [weak self] error in
            if let error = error {
                os_log("MirroringSessionReceiver: setRemoteDescription failed: %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                return
            }
            os_log("MirroringSessionReceiver: remote description set", log: Self.log, type: .info)
            guard let self = self else { return }
            self.queue.async {
                self.remoteDescriptionSet = true
                self.pendingRemoteCandidates.forEach { self.peerConnection?.add($0) }
                self.pendingRemoteCandidates.removeAll()
                self.createAnswer()
            }
        })
    }

    private func createAnswer() {
        guard let pc = peerConnection else { return }

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil,
                                              optionalConstraints: nil)
        pc.answer(for: constraints, completionHandler: { [weak self] sdp, error in
            if let error = error {
                os_log("MirroringSessionReceiver: createAnswer failed: %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                return
            }
            guard let sdp = sdp else { return }
            self?.queue.async {
                self?.peerConnection?.setLocalDescription(sdp, completionHandler: { [weak self] error in
                    if let error = error {
                        os_log("MirroringSessionReceiver: setLocalDescription failed: %{public}@",
                               log: Self.log, type: .error, error.localizedDescription)
                        return
                    }
                    os_log("MirroringSessionReceiver: local description set", log: Self.log, type: .info)
                    guard let self = self, let sessionId = self.sessionId else { return }
                    self.onAnswer?(sessionId, sdp.sdp)
                })
            }
        })
    }

    // MARK: - ICE Candidate

    private func handleIceCandidate(json: [String: Any]) {
        queue.async {
            guard let candidateString = json["candidate"] as? String,
                  let sdpMLineIndex = json["sdp_mline_index"] as? Int32 else {
                os_log("MirroringSessionReceiver: invalid ice_candidate",
                       log: Self.log, type: .error)
                return
            }
            let sdpMid = (json["sdp_mid"] as? String) ?? ""

            let candidate = RTCIceCandidate(sdp: candidateString,
                                            sdpMLineIndex: sdpMLineIndex,
                                            sdpMid: sdpMid)
            if self.remoteDescriptionSet {
                self.peerConnection?.add(candidate)
            } else {
                self.pendingRemoteCandidates.append(candidate)
            }
        }
    }

    // MARK: - PeerConnection setup

    private func ensurePeerConnection() {
        guard peerConnection == nil else { return }

        let encoderFactory = RTCDefaultVideoEncoderFactory()
        let decoderFactory = RTCDefaultVideoDecoderFactory()

        pcFactory = RTCPeerConnectionFactory(encoderFactory: encoderFactory,
                                              decoderFactory: decoderFactory)

        let config = RTCConfiguration()
        config.iceServers = [] // No STUN/TURN - LAN only

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil,
                                               optionalConstraints: nil)

        peerConnection = pcFactory?.peerConnection(with: config,
                                                    constraints: constraints,
                                                    delegate: self)

        os_log("MirroringSessionReceiver: peer connection created", log: Self.log, type: .info)
    }

    // MARK: - RTCPeerConnectionDelegate

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didAdd stream: RTCMediaStream) {
        queue.async { [weak self] in
            guard let self = self, !self.isStopping else { return }
            os_log("MirroringSessionReceiver: did add stream", log: Self.log, type: .info)
            for track in stream.videoTracks {
                self.attachVideoTrack(track)
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didAdd receiver: RTCRtpReceiver,
                        streams mediaStreams: [RTCMediaStream]) {
        queue.async { [weak self] in
            guard let self = self, !self.isStopping else { return }
            os_log("MirroringSessionReceiver: did add receiver", log: Self.log, type: .info)
            self.attachVideoTrack(receiver.track)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didStartReceivingOn transceiver: RTCRtpTransceiver) {
        queue.async { [weak self] in
            guard let self = self, !self.isStopping else { return }
            os_log("MirroringSessionReceiver: did start receiving on transceiver",
                   log: Self.log, type: .info)
            self.attachVideoTrack(transceiver.receiver.track)
        }
    }

    private func attachVideoTrack(_ track: RTCMediaStreamTrack?) {
        guard let videoTrack = track as? RTCVideoTrack else {
            os_log("MirroringSessionReceiver: attachVideoTrack track is not RTCVideoTrack",
                   log: Self.log, type: .info)
            return
        }
        if let existing = self.videoTrack, existing.trackId == videoTrack.trackId { return }
        if let existing = self.videoTrack, let renderer = videoRenderer {
            existing.remove(renderer)
        }
        self.videoTrack = videoTrack
        if let renderer = videoRenderer {
            os_log("MirroringSessionReceiver: attaching video track to renderer",
                   log: Self.log, type: .info)
            videoTrack.add(renderer)
        } else {
            os_log("MirroringSessionReceiver: video track added but renderer is nil",
                   log: Self.log, type: .info)
        }
        // Frame dimensions arrive through RTCMTLNSVideoView's delegate.
        onVideoTrackAdded?(videoTrack)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didRemove stream: RTCMediaStream) {
        queue.async { [weak self] in
            guard let self = self, !self.isStopping else { return }
            os_log("MirroringSessionReceiver: did remove stream", log: Self.log, type: .info)
            self.stop()
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange newState: RTCPeerConnectionState) {
        queue.async { [weak self] in
            guard let self = self, !self.isStopping else { return }
            os_log("MirroringSessionReceiver: connection state changed to %{public}ld",
                   log: Self.log, type: .info, newState.rawValue)
            if newState == .failed || newState == .disconnected || newState == .closed {
                self.stop()
                self.onConnectionLost?()
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange iceConnectionState: RTCIceConnectionState) {
        queue.async { [weak self] in
            guard let self = self, !self.isStopping else { return }
            os_log("MirroringSessionReceiver: ICE state changed to %{public}ld",
                   log: Self.log, type: .info, iceConnectionState.rawValue)
            if iceConnectionState == .failed || iceConnectionState == .disconnected ||
                iceConnectionState == .closed {
                self.stop()
                self.onConnectionLost?()
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange iceGatheringState: RTCIceGatheringState) {
        // No-op
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didRemove candidates: [RTCIceCandidate]) {
        // No-op
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didOpen dataChannel: RTCDataChannel) {
        // No-op
    }

    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {
        // No-op
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange signalingState: RTCSignalingState) {
        // No-op
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didGenerate candidate: RTCIceCandidate) {
        queue.async { [weak self] in
            guard let self = self, let sessionId = self.sessionId, !self.isStopping else { return }
            self.onIceCandidate?(sessionId, candidate)
        }
    }

    // MARK: - Teardown

    /// Stop the session. Safe to call from any thread, idempotent.
    func stop() {
        queue.async { self._stop() }
    }

    /// Stop and wait until teardown completes. Used before handing the shared
    /// video view to a new receiver so the old track cannot detach from the
    /// renderer after the new track has attached.
    func stopAndWait() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            _stop()
            return
        }
        queue.sync { self._stop() }
    }

    /// Must be called on `queue`.
    private func _stop() {
        guard !isStopping else { return }
        isStopping = true
        stopStats()

        if let track = videoTrack, let renderer = videoRenderer {
            track.remove(renderer)
        }
        videoTrack = nil
        videoRenderer = nil

        peerConnection?.close()
        peerConnection = nil
        pcFactory = nil

        sessionId = nil
        remoteDescriptionSet = false
        pendingRemoteCandidates.removeAll()
        lastBytesReceived = 0
        lastFramesDecoded = 0
        lastStatsTimeMs = 0
        lastRttMs = 0

        os_log("MirroringSessionReceiver: session stopped", log: Self.log, type: .info)
    }

    /// Reconnect: tear down and signal the caller to start a new offer.
    func reconnect() {
        queue.async {
            self._stop()
            self.onReconnect?()
        }
    }

    // MARK: - Stats collection for debug overlay

    /// Must be called on `queue`.
    private func startStats() {
        stopStats()
        lastBytesReceived = 0
        lastFramesDecoded = 0
        lastRttMs = 0
        lastStatsTimeMs = Int64(Date().timeIntervalSince1970 * 1000)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            self?.collectStats()
        }
        statsTimer = timer
        timer.resume()
    }

    /// Must be called on `queue`.
    private func stopStats() {
        statsTimer?.cancel()
        statsTimer = nil
        lastBytesReceived = 0
        lastFramesDecoded = 0
        lastRttMs = 0
        lastStatsTimeMs = 0
    }

    /// Must be called on `queue`.
    private func collectStats() {
        guard !isStopping, let pc = peerConnection else { return }
        pc.statistics(completionHandler: { [weak self] report in
            self?.queue.async {
                self?.handleStats(report)
            }
        })
    }

    /// Must be called on `queue`.
    private func handleStats(_ report: RTCStatisticsReport) {
        guard !isStopping else { return }

        var bytesReceived: Int64 = 0
        var framesDecoded: Int64 = 0
        var hasInboundVideo = false
        for statistic in report.statistics.values {
            let values = statistic.values
            switch statistic.type {
            case "inbound-rtp":
                let kind = (values["kind"] as? String) ?? (values["mediaType"] as? String)
                guard kind == "video" else { continue }
                if let bytes = values["bytesReceived"] as? NSNumber {
                    bytesReceived += bytes.int64Value
                }
                if let frames = values["framesDecoded"] as? NSNumber {
                    framesDecoded += frames.int64Value
                }
                hasInboundVideo = true
            case "candidate-pair":
                let selected = (values["selected"] as? NSNumber)?.boolValue ?? false
                let nominated = (values["nominated"] as? NSNumber)?.boolValue ?? false
                if selected || nominated,
                   let rtt = values["currentRoundTripTime"] as? NSNumber {
                    lastRttMs = Int((rtt.doubleValue * 1000.0).rounded())
                }
            default:
                break
            }
        }
        guard hasInboundVideo else { return }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let elapsedSeconds = Double(nowMs - lastStatsTimeMs) / 1000.0
        guard elapsedSeconds > 0 else { return }

        if bytesReceived < lastBytesReceived || framesDecoded < lastFramesDecoded {
            lastBytesReceived = bytesReceived
            lastFramesDecoded = framesDecoded
            lastStatsTimeMs = nowMs
            return
        }

        let bytesDelta = bytesReceived - lastBytesReceived
        let framesDelta = framesDecoded - lastFramesDecoded
        let fps = Int((Double(framesDelta) / elapsedSeconds).rounded())
        let framesPerSecond = Int(framesDelta) // frames decoded this interval (1 s)
        let bitrateMbps = Double(bytesDelta) * 8.0 / 1_000_000.0 / elapsedSeconds
        lastBytesReceived = bytesReceived
        lastFramesDecoded = framesDecoded
        lastStatsTimeMs = nowMs

        // Signal that at least one frame has been decoded/rendered.
        if framesDecoded > 0 {
            onFrameReceived?()
        }

        os_log("MirroringSessionReceiver: stats fps=%{public}d mbps=%{public}.2f rtt=%{public}d frames=%{public}d",
               log: Self.log, type: .debug, fps, bitrateMbps, lastRttMs, framesPerSecond)
        onStats?(fps, bitrateMbps, lastRttMs, framesPerSecond)
    }
}
