import Foundation

/// Strict parser for the v1 signaling envelope (shared/protocol/signaling-schema.json).
/// Rejects unknown type, wrong version, missing device_id, and extra fields.
enum SignalingError: Error {
    case invalidJSON, notAnObject, unknownType, wrongVersion, missingDeviceId, extraFields(String), missingField(String), wrongFieldType(String), invalidReason
}

enum SignalingMessage {
    case pairRequest(PairRequest)
    case pairResult(PairResult)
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
        // Reject extra fields beyond the envelope.
        let allowedEnvelope = Set(["type", "version", "device_id"])
        let extraEnvelope = Set(json.keys).subtracting(allowedEnvelope)
        if !extraEnvelope.isEmpty {
            throw SignalingError.extraFields(extraEnvelope.sorted().description)
        }

        switch type {
        case "pair_request":
            return try parsePairRequest(json)
        case "pair_result":
            return try parsePairResult(json)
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
}
