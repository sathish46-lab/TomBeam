import Foundation

/// Strict parser for the v1 signaling envelope (shared/protocol/signaling-schema.json).
/// Rejects unknown type, wrong version, missing device_id, and extra fields.
enum SignalingError: Error, Equatable {
    case invalidJSON, notAnObject, unknownType, wrongVersion, missingDeviceId, extraFields(String), missingField(String), wrongFieldType(String), invalidReason
}

enum SignalingMessage {
    case pairRequest(PairRequest)
    case pairResult(PairResult)
    case sessionOffer(SessionOffer)
    case sessionAnswer(SessionAnswer)
    case iceCandidate(IceCandidate)
    case sessionStarted(SessionStarted)
    case sessionStopped(SessionStopped)
    case connectionFailed(ConnectionFailed)
}

struct PairRequest {
    let type = "pair_request"
    let version: Int
    let deviceId: String
    let deviceName: String
    let platform: String
    let token: String
    let deviceCertFingerprint: String
}

struct PairResult {
    let type = "pair_result"
    let version: Int
    let deviceId: String
    let success: Bool
    let macName: String?
    let reason: String?
}

struct SessionOffer {
    let type = "session_offer"
    let version: Int
    let deviceId: String
    let sessionId: String
    let direction: String
    let sdp: String
}

struct SessionAnswer {
    let type = "session_answer"
    let version: Int
    let deviceId: String
    let sessionId: String
    let sdp: String
}

struct IceCandidate {
    let type = "ice_candidate"
    let version: Int
    let deviceId: String
    let sessionId: String
    let candidate: String
    let sdpMid: String?
    let sdpMLineIndex: Int
    let usernameFragment: String?
}

struct SessionStarted {
    let type = "session_started"
    let version: Int
    let deviceId: String
    let sessionId: String
    let direction: String
}

struct SessionStopped {
    let type = "session_stopped"
    let version: Int
    let deviceId: String
    let sessionId: String
    let reason: String
}

struct ConnectionFailed {
    let type = "connection_failed"
    let version: Int
    let deviceId: String
    let sessionId: String
    let code: String
    let message: String
}

enum SignalingParser {
    static let version = 1

    /// Parse a raw JSON text message into a typed signaling message.
    static func parse(_ text: String) throws -> SignalingMessage {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SignalingError.invalidJSON
        }
        return try parseObject(json)
    }

    private static func parseObject(_ json: [String: Any]) throws -> SignalingMessage {
        guard let type = json["type"] as? String else {
            throw SignalingError.missingField("type")
        }
        guard json["version"] as? Int == version else {
            throw SignalingError.wrongVersion
        }
        guard let deviceId = json["device_id"] as? String, !deviceId.isEmpty else {
            throw SignalingError.missingDeviceId
        }
        switch type {
        case "pair_request":
            return try parsePairRequest(json)
        case "pair_result":
            return try parsePairResult(json)
        case "session_offer":
            return try parseSessionOffer(json)
        case "session_answer":
            return try parseSessionAnswer(json)
        case "ice_candidate":
            return try parseIceCandidate(json)
        case "session_started":
            return try parseSessionStarted(json)
        case "session_stopped":
            return try parseSessionStopped(json)
        case "connection_failed":
            return try parseConnectionFailed(json)
        default:
            throw SignalingError.unknownType
        }
    }

    private static func parsePairRequest(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "device_name", "platform", "token", "device_cert_fingerprint"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let token = json["token"] as? String, !token.isEmpty else {
            throw SignalingError.missingField("token")
        }
        guard let fingerprint = json["device_cert_fingerprint"] as? String, !fingerprint.isEmpty else {
            throw SignalingError.missingField("device_cert_fingerprint")
        }
        let deviceName = json["device_name"] as? String ?? ""
        let platform = json["platform"] as? String ?? ""
        return .pairRequest(PairRequest(version: version, deviceId: json["device_id"] as! String,
                                        deviceName: deviceName, platform: platform,
                                        token: token, deviceCertFingerprint: fingerprint))
    }

    private static func parsePairResult(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "success", "mac_name", "reason"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let success = json["success"] as? Bool else {
            throw SignalingError.missingField("success")
        }
        let deviceId = json["device_id"] as! String
        let macName = json["mac_name"] as? String
        let reason = json["reason"] as? String
        if success {
            guard let macName = macName, !macName.isEmpty else {
                throw SignalingError.missingField("mac_name")
            }
        } else {
            guard let reason = reason, !reason.isEmpty else {
                throw SignalingError.invalidReason
            }
        }
        return .pairResult(PairResult(version: version, deviceId: deviceId, success: success,
                                      macName: macName, reason: reason))
    }

    private static func parseSessionOffer(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "session_id", "direction", "sdp"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let sessionId = json["session_id"] as? String, !sessionId.isEmpty else {
            throw SignalingError.missingField("session_id")
        }
        guard let direction = json["direction"] as? String, !direction.isEmpty else {
            throw SignalingError.missingField("direction")
        }
        guard let sdp = json["sdp"] as? String, !sdp.isEmpty else {
            throw SignalingError.missingField("sdp")
        }
        return .sessionOffer(SessionOffer(version: version, deviceId: json["device_id"] as! String,
                                          sessionId: sessionId, direction: direction, sdp: sdp))
    }

    private static func parseSessionAnswer(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "session_id", "sdp"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let sessionId = json["session_id"] as? String, !sessionId.isEmpty else {
            throw SignalingError.missingField("session_id")
        }
        guard let sdp = json["sdp"] as? String, !sdp.isEmpty else {
            throw SignalingError.missingField("sdp")
        }
        return .sessionAnswer(SessionAnswer(version: version, deviceId: json["device_id"] as! String,
                                            sessionId: sessionId, sdp: sdp))
    }

    private static func parseIceCandidate(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "session_id", "candidate", "sdp_mid", "sdp_mline_index", "username_fragment"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let sessionId = json["session_id"] as? String, !sessionId.isEmpty else {
            throw SignalingError.missingField("session_id")
        }
        guard let candidate = json["candidate"] as? String, !candidate.isEmpty else {
            throw SignalingError.missingField("candidate")
        }
        guard let sdpMLineIndex = json["sdp_mline_index"] as? Int else {
            throw SignalingError.missingField("sdp_mline_index")
        }
        let sdpMid = json["sdp_mid"] as? String
        let usernameFragment = json["username_fragment"] as? String
        return .iceCandidate(IceCandidate(version: version, deviceId: json["device_id"] as! String,
                                          sessionId: sessionId, candidate: candidate,
                                          sdpMid: sdpMid, sdpMLineIndex: sdpMLineIndex,
                                          usernameFragment: usernameFragment))
    }

    private static func parseSessionStarted(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "session_id", "direction"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let sessionId = json["session_id"] as? String, !sessionId.isEmpty else {
            throw SignalingError.missingField("session_id")
        }
        guard let direction = json["direction"] as? String, !direction.isEmpty else {
            throw SignalingError.missingField("direction")
        }
        return .sessionStarted(SessionStarted(version: version, deviceId: json["device_id"] as! String,
                                              sessionId: sessionId, direction: direction))
    }

    private static func parseSessionStopped(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "session_id", "reason"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let sessionId = json["session_id"] as? String, !sessionId.isEmpty else {
            throw SignalingError.missingField("session_id")
        }
        guard let reason = json["reason"] as? String, !reason.isEmpty else {
            throw SignalingError.missingField("reason")
        }
        return .sessionStopped(SessionStopped(version: version, deviceId: json["device_id"] as! String,
                                              sessionId: sessionId, reason: reason))
    }

    private static func parseConnectionFailed(_ json: [String: Any]) throws -> SignalingMessage {
        let allowed = Set(["type", "version", "device_id", "session_id", "code", "message"])
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
        guard let sessionId = json["session_id"] as? String, !sessionId.isEmpty else {
            throw SignalingError.missingField("session_id")
        }
        guard let code = json["code"] as? String, !code.isEmpty else {
            throw SignalingError.missingField("code")
        }
        guard let message = json["message"] as? String, !message.isEmpty else {
            throw SignalingError.missingField("message")
        }
        return .connectionFailed(ConnectionFailed(version: version, deviceId: json["device_id"] as! String,
                                                  sessionId: sessionId, code: code, message: message))
    }
}
