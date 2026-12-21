import WebRTC
import Foundation
import os

/// Handles incoming screen-share sessions from paired Android clients on the Mac.
/// Creates an RTCPeerConnection, processes SDP offer/answer and ICE candidates,
/// and renders the remote video track.
final class MirroringSessionReceiver: NSObject, RTCPeerConnectionDelegate {

    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MirroringSession")

    private var peerConnection: RTCPeerConnection?
    private var pcFactory: RTCPeerConnectionFactory?
    private var videoTrack: RTCVideoTrack?
    private var videoRenderer: RTCMTLNSVideoView?
    var onVideoTrackAdded: ((RTCVideoTrack) -> Void)?
    var onAnswer: ((String) -> Void)?
    var onIceCandidate: ((String) -> Void)?

    /// Set the view where remote video will be rendered.
    func setVideoRenderer(_ view: RTCMTLNSVideoView) {
        self.videoRenderer = view
        if let track = videoTrack {
            track.add(view)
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
            os_log("MirroringSessionReceiver: unhandled message type %{public}@", log: Self.log, type: .info, type)
            return nil
        }
    }

    // MARK: - Offer / Answer

    private func handleOffer(json: [String: Any]) -> String? {
        guard let sdpString = json["sdp"] as? String else {
            os_log("MirroringSessionReceiver: invalid session_offer SDP", log: Self.log, type: .error)
            return nil
        }

        let sdp = RTCSessionDescription(type: .offer, sdp: sdpString)
        ensurePeerConnection()

        peerConnection?.setRemoteDescription(sdp, completionHandler: { [weak self] error in
            if let error = error {
                os_log("MirroringSessionReceiver: setRemoteDescription failed: %{public}@", log: Self.log, type: .error, error.localizedDescription)
                return
            }
            os_log("MirroringSessionReceiver: remote description set", log: Self.log, type: .info)
            self?.createAnswer()
        })

        return nil
    }

    private func createAnswer() {
        guard let pc = peerConnection else { return }

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil,
                                              optionalConstraints: nil)
        pc.answer(for: constraints, completionHandler: { [weak self] sdp, error in
            if let error = error {
                os_log("MirroringSessionReceiver: createAnswer failed: %{public}@", log: Self.log, type: .error, error.localizedDescription)
                return
            }
            guard let sdp = sdp else { return }
            self?.peerConnection?.setLocalDescription(sdp, completionHandler: { [weak self] error in
                if let error = error {
                    os_log("MirroringSessionReceiver: setLocalDescription failed: %{public}@", log: Self.log, type: .error, error.localizedDescription)
                    return
                }
                os_log("MirroringSessionReceiver: local description set", log: Self.log, type: .info)
                self?.onAnswer?(sdp.sdp)
            })
        })
    }

    // MARK: - ICE Candidate

    private func handleIceCandidate(json: [String: Any]) {
        guard let candidateString = json["candidate"] as? String,
              let sdpMLineIndex = json["sdp_mline_index"] as? Int32,
              let sdpMid = json["sdp_mid"] as? String else {
            os_log("MirroringSessionReceiver: invalid ice_candidate", log: Self.log, type: .error)
            return
        }

        let candidate = RTCIceCandidate(sdp: candidateString,
                                        sdpMLineIndex: sdpMLineIndex,
                                        sdpMid: sdpMid)
        peerConnection?.add(candidate)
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
        os_log("MirroringSessionReceiver: did add stream", log: Self.log, type: .info)
        for track in stream.videoTracks {
            self.videoTrack = track
            if let renderer = videoRenderer {
                track.add(renderer)
            }
            onVideoTrackAdded?(track)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didRemove stream: RTCMediaStream) {
        os_log("MirroringSessionReceiver: did remove stream", log: Self.log, type: .info)
        stop()
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange newState: RTCPeerConnectionState) {
        os_log("MirroringSessionReceiver: connection state changed to %{public}ld", log: Self.log, type: .info, newState.rawValue)
        if newState == .failed || newState == .disconnected || newState == .closed {
            stop()
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didGenerate candidate: RTCIceCandidate) {
        onIceCandidate?(candidate.sdp)
    }

    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {
        // No-op
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange signalingState: RTCSignalingState) {
        // No-op
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange iceConnectionState: RTCIceConnectionState) {
        os_log("MirroringSessionReceiver: ICE state changed to %{public}ld", log: Self.log, type: .info, iceConnectionState.rawValue)
        if iceConnectionState == .failed || iceConnectionState == .disconnected || iceConnectionState == .closed {
            stop()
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

    // MARK: - Teardown

    func stop() {
        if let track = videoTrack, let renderer = videoRenderer {
            track.remove(renderer)
        }
        videoTrack = nil
        videoRenderer = nil
        peerConnection?.close()
        peerConnection = nil
        pcFactory = nil
        os_log("MirroringSessionReceiver: session stopped", log: Self.log, type: .info)
    }
}
