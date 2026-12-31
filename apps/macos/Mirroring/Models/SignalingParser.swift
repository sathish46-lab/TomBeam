import Foundation

/// Strict parser for the v3 signaling envelope (shared/protocol/signaling-schema.json).
/// Rejects unknown type, wrong version, missing device_id, and extra fields.
enum SignalingError: Error, Equatable {
    case invalidJSON, notAnObject, unknownType, wrongVersion, missingDeviceId
    case extraFields(String), missingField(String), wrongFieldType(String)
    case invalidField(String), invalidReason
}

enum SignalingMessage {
    case pairRequest(PairRequest)
    case pairResult(PairResult)
    case sessionOffer(SessionOffer)
    case sessionAnswer(SessionAnswer)
    case keyframeRequest(KeyframeRequest)
    case sessionStarted(SessionStarted)
    case sessionStopped(SessionStopped)
    case connectionFailed(ConnectionFailed)
    case clipboardSync(ClipboardSync)
    case clipboardChunk(ClipboardChunk)
}

struct PairRequest: Equatable {
    let type = "pair_request"
    let version: Int
    let deviceId: String
    let deviceName: String
    let platform: String
    let token: String
    let deviceCertFingerprint: String
}

struct PairResult: Equatable {
    let type = "pair_result"
    let version: Int
    let deviceId: String
    let success: Bool
    let macName: String?
    let reason: String?
}

struct VideoParams: Equatable {
    let codec: String
    let profile: String
    let level: Int
    let width: Int
    let height: Int
    let fps: Int
    let bitrateBps: Int
    let keyframeIntervalMs: Int

    var jsonObject: [String: Any] {
        [
            "codec": codec,
            "profile": profile,
            "level": level,
            "width": width,
            "height": height,
            "fps": fps,
            "bitrate_bps": bitrateBps,
            "keyframe_interval_ms": keyframeIntervalMs,
        ]
    }
}

struct AudioParams: Equatable {
    let codec: String
    let sampleRate: Int
    let channels: Int
    let bitrateBps: Int

    var jsonObject: [String: Any] {
        [
            "codec": codec,
            "sample_rate": sampleRate,
            "channels": channels,
            "bitrate_bps": bitrateBps,
        ]
    }
}

struct SessionSecurity: Equatable {
    let ssrc: UInt32
}

struct SessionAnswerSecurity: Equatable {
    let token: String
    let mediaSecretHex: String?
}

struct SessionOffer: Equatable {
    let type = "session_offer"
    let version: Int
    let deviceId: String
    let sessionId: String
    let direction: String
    let transport: String
    let mediaPort: Int
    let video: VideoParams
    let audio: AudioParams
    let security: SessionSecurity
}

struct SessionAnswer: Equatable {
    let type = "session_answer"
    let version: Int
    let deviceId: String
    let sessionId: String
    let transport: String
    let mediaPort: Int
    let video: VideoParams
    let audio: AudioParams
    let security: SessionAnswerSecurity

    var jsonObject: [String: Any] {
        var securityDict: [String: Any] = ["token": security.token]
        if let mediaSecretHex = security.mediaSecretHex {
            securityDict["media_secret_hex"] = mediaSecretHex
        }
        return [
            "type": type,
            "version": version,
            "device_id": deviceId,
            "session_id": sessionId,
            "transport": transport,
            "media_port": mediaPort,
            "video": video.jsonObject,
            "audio": audio.jsonObject,
            "security": securityDict,
        ]
    }
}

struct KeyframeRequest: Equatable {
    let type = "keyframe_request"
    let version: Int
    let deviceId: String
    let sessionId: String
    let ssrc: UInt32
    let reason: String

    var jsonObject: [String: Any] {
        [
            "type": type,
            "version": version,
            "device_id": deviceId,
            "session_id": sessionId,
            "ssrc": Int(ssrc),
            "reason": reason,
        ]
    }
}

struct SessionStarted: Equatable {
    let type = "session_started"
    let version: Int
    let deviceId: String
    let sessionId: String
    let direction: String
}

struct SessionStopped: Equatable {
    let type = "session_stopped"
    let version: Int
    let deviceId: String
    let sessionId: String
    let reason: String

    var jsonObject: [String: Any] {
        [
            "type": type,
            "version": version,
            "device_id": deviceId,
            "session_id": sessionId,
            "reason": reason,
        ]
    }
}

struct ConnectionFailed: Equatable {
    let type = "connection_failed"
    let version: Int
    let deviceId: String
    let sessionId: String
    let code: String
    let message: String

    var jsonObject: [String: Any] {
        [
            "type": type,
            "version": version,
            "device_id": deviceId,
            "session_id": sessionId,
            "code": code,
            "message": message,
        ]
    }
}

struct ClipboardFormat: Equatable {
    let mime: String
    let size: Int
    let sha256: String
    let data: Data?

    var jsonObject: [String: Any] {
        var dict: [String: Any] = [
            "mime": mime,
            "size": size,
            "sha256": sha256,
        ]
        if let data = data {
            dict["data"] = data.base64EncodedString()
        }
        return dict
    }
}

struct ClipboardSync: Equatable {
    let type = "clipboard_sync"
    let version: Int
    let deviceId: String
    let sessionId: String?
    let clipId: String
    let origin: String
    let formats: [ClipboardFormat]
    let chunkCounts: [Int]

    var jsonObject: [String: Any] {
        var dict: [String: Any] = [
            "type": type,
            "version": version,
            "device_id": deviceId,
            "clip_id": clipId,
            "origin": origin,
            "formats": formats.map { $0.jsonObject },
            "chunk_counts": chunkCounts,
        ]
        if let sessionId = sessionId {
            dict["session_id"] = sessionId
        }
        return dict
    }
}

struct ClipboardChunk: Equatable {
    let type = "clipboard_chunk"
    let version: Int
    let deviceId: String
    let sessionId: String?
    let clipId: String
    let formatIndex: Int
    let index: Int
    let total: Int
    let data: Data
    let sha256: String

    var jsonObject: [String: Any] {
        var dict: [String: Any] = [
            "type": type,
            "version": version,
            "device_id": deviceId,
            "clip_id": clipId,
            "format_index": formatIndex,
            "index": index,
            "total": total,
            "data": data.base64EncodedString(),
            "sha256": sha256,
        ]
        if let sessionId = sessionId {
            dict["session_id"] = sessionId
        }
        return dict
    }
}

enum SignalingParser {
    static let version = 3

    private static let directions: Set<String> = ["android_to_mac", "mac_to_android"]
    private static let transports: Set<String> = ["wifi", "usb", "udp"]
    private static let mediaTokenPattern = "^[A-Za-z0-9_-]{32,256}$"
    private static let videoCodecs: Set<String> = ["h264", "hevc"]
    private static let videoProfiles: Set<String> = ["constrained_baseline", "baseline", "main"]
    private static let audioCodecs: Set<String> = ["aac_lc"]
    private static let keyframeReasons: Set<String> = ["packet_loss", "decode_error", "quality_change", "startup"]
    private static let stopReasons: Set<String> = [
        "user_stopped", "capture_stopped", "permission_revoked",
        "peer_disconnected", "connection_lost", "error",
    ]
    private static let failureCodes: Set<String> = [
        "peer_unreachable", "media_failed", "negotiation_failed", "timeout",
        "capture_unavailable", "permission_denied", "protocol_error", "internal_error",
        "unpaired_device",
    ]
    private static let pairFailureReasons: Set<String> = [
        "invalid_token", "expired_token", "too_many_attempts",
        "unpaired_device", "invalid_request", "internal_error",
        "identity_changed",
    ]
    private static let clipboardMimes: Set<String> = ["text/plain", "text/html", "image/png"]
    private static let clipboardMaxTextBytes = 1_048_576   // 1 MB
    private static let clipboardMaxImageBytes = 10_485_760 // 10 MB
    private static let clipboardInlineMaxBytes = 262_144   // 256 KB
    private static let clipboardChunkBytes = 65_536        // 64 KB
    private static let clipboardMaxFormats = 3

    /// Parse a raw JSON text message into a typed signaling message.
    static func parse(_ text: String) throws -> SignalingMessage {
        guard let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              let json = value as? [String: Any] else {
            throw SignalingError.invalidJSON
        }
        return try parseObject(json)
    }

    private static func parseObject(_ json: [String: Any]) throws -> SignalingMessage {
        guard let type = json["type"] as? String else {
            throw SignalingError.missingField("type")
        }
        guard let rawVersion = int(json["version"]), rawVersion == version else {
            throw SignalingError.wrongVersion
        }
        guard let deviceId = json["device_id"] as? String,
              matches(deviceId, "^[A-Za-z0-9_-]{8,64}$") else {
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
        case "keyframe_request":
            return try parseKeyframeRequest(json)
        case "session_started":
            return try parseSessionStarted(json)
        case "session_stopped":
            return try parseSessionStopped(json)
        case "connection_failed":
            return try parseConnectionFailed(json)
        case "clipboard_sync":
            return try parseClipboardSync(json)
        case "clipboard_chunk":
            return try parseClipboardChunk(json)
        default:
            throw SignalingError.unknownType
        }
    }

    private static func rejectExtra(_ json: [String: Any], allowed: Set<String>) throws {
        let extra = Set(json.keys).subtracting(allowed)
        if !extra.isEmpty { throw SignalingError.extraFields(extra.sorted().description) }
    }

    private static func parsePairRequest(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set([
            "type", "version", "device_id", "device_name", "platform",
            "token", "device_cert_fingerprint",
        ]))
        let deviceName = try string(json, "device_name")
        guard !deviceName.isEmpty, deviceName.count <= 64 else {
            throw SignalingError.invalidField("device_name")
        }
        let platform = try string(json, "platform")
        guard ["android", "macos"].contains(platform) else {
            throw SignalingError.invalidField("platform")
        }
        let token = try string(json, "token")
        guard matches(token, "^([A-Za-z0-9_-]{32,256}|[0-9]{9})$") else {
            throw SignalingError.invalidField("token")
        }
        let fingerprint = try string(json, "device_cert_fingerprint")
        guard matches(fingerprint, "^[0-9a-f]{64}$") else {
            throw SignalingError.invalidField("device_cert_fingerprint")
        }
        return .pairRequest(PairRequest(
            version: version,
            deviceId: json["device_id"] as! String,
            deviceName: deviceName,
            platform: platform,
            token: token,
            deviceCertFingerprint: fingerprint
        ))
    }

    private static func parsePairResult(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set(["type", "version", "device_id", "success", "mac_name", "reason"]))
        guard let success = json["success"] as? Bool else {
            throw SignalingError.missingField("success")
        }
        let deviceId = json["device_id"] as! String
        let macName = try optionalString(json, "mac_name")
        let reason = try optionalString(json, "reason")
        if success {
            guard let macName, !macName.isEmpty else {
                throw SignalingError.missingField("mac_name")
            }
        } else {
            guard let reason, pairFailureReasons.contains(reason) else {
                throw SignalingError.invalidReason
            }
        }
        return .pairResult(PairResult(
            version: version, deviceId: deviceId, success: success,
            macName: macName, reason: reason
        ))
    }

    private static func parseSessionOffer(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set([
            "type", "version", "device_id", "session_id", "direction",
            "transport", "media_port", "video", "audio", "security",
        ]))
        let sessionId = try validSessionId(json)
        let direction = try enumString(json, "direction", allowed: directions)
        let transport = try enumString(json, "transport", allowed: transports)
        let mediaPort = try intInRange(json, "media_port", 1024...65535)
        let video = try parseVideo(try object(json, "video"))
        let audio = try parseAudio(try object(json, "audio"))
        let securityJSON = try object(json, "security")
        try rejectExtra(securityJSON, allowed: Set(["ssrc"]))
        guard let ssrcValue = int(securityJSON["ssrc"]), (1...0xFFFF_FFFF).contains(ssrcValue) else {
            throw SignalingError.invalidField("ssrc")
        }
        return .sessionOffer(SessionOffer(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: sessionId,
            direction: direction,
            transport: transport,
            mediaPort: mediaPort,
            video: video,
            audio: audio,
            security: SessionSecurity(ssrc: UInt32(ssrcValue))
        ))
    }

    private static func parseSessionAnswer(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set([
            "type", "version", "device_id", "session_id",
            "transport", "media_port", "video", "audio", "security",
        ]))
        let securityJSON = try object(json, "security")
        try rejectExtra(securityJSON, allowed: Set(["token", "media_secret_hex"]))
        let token = try string(securityJSON, "token")
        guard matches(token, mediaTokenPattern) else { throw SignalingError.invalidField("token") }
        var mediaSecretHex: String? = nil
        if let hex = securityJSON["media_secret_hex"] as? String {
            guard matches(hex, "^[0-9a-f]{64}$") else {
                throw SignalingError.invalidField("media_secret_hex")
            }
            mediaSecretHex = hex
        }
        if let transport = try? enumString(json, "transport", allowed: transports), transport == "udp" {
            guard mediaSecretHex != nil else {
                throw SignalingError.missingField("media_secret_hex")
            }
        }
        return .sessionAnswer(SessionAnswer(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: try validSessionId(json),
            transport: try enumString(json, "transport", allowed: transports),
            mediaPort: try intInRange(json, "media_port", 1024...65535),
            video: try parseVideo(try object(json, "video")),
            audio: try parseAudio(try object(json, "audio")),
            security: SessionAnswerSecurity(token: token, mediaSecretHex: mediaSecretHex)
        ))
    }

    private static func parseKeyframeRequest(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set(["type", "version", "device_id", "session_id", "ssrc", "reason"]))
        guard let ssrcValue = int(json["ssrc"]), (1...0xFFFF_FFFF).contains(ssrcValue) else {
            throw SignalingError.invalidField("ssrc")
        }
        return .keyframeRequest(KeyframeRequest(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: try validSessionId(json),
            ssrc: UInt32(ssrcValue),
            reason: try enumString(json, "reason", allowed: keyframeReasons)
        ))
    }

    private static func parseSessionStarted(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set(["type", "version", "device_id", "session_id", "direction"]))
        return .sessionStarted(SessionStarted(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: try validSessionId(json),
            direction: try enumString(json, "direction", allowed: directions)
        ))
    }

    private static func parseSessionStopped(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set(["type", "version", "device_id", "session_id", "reason"]))
        return .sessionStopped(SessionStopped(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: try validSessionId(json),
            reason: try enumString(json, "reason", allowed: stopReasons)
        ))
    }

    private static func parseConnectionFailed(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set(["type", "version", "device_id", "session_id", "code", "message"]))
        let message = try string(json, "message")
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, message.count <= 256 else {
            throw SignalingError.invalidField("message")
        }
        return .connectionFailed(ConnectionFailed(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: try validSessionId(json),
            code: try enumString(json, "code", allowed: failureCodes),
            message: message
        ))
    }

    private static func parseClipboardSync(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set(["type", "version", "device_id", "session_id", "clip_id", "origin", "formats", "chunk_counts"]))
        let clipId = try string(json, "clip_id")
        guard matches(clipId, "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$") else {
            throw SignalingError.invalidField("clip_id")
        }
        let origin = try enumString(json, "origin", allowed: ["android", "macos"])
        guard let formatsArray = json["formats"] as? [[String: Any]],
              !formatsArray.isEmpty, formatsArray.count <= clipboardMaxFormats else {
            throw SignalingError.invalidField("formats")
        }
        var formats: [ClipboardFormat] = []
        var seenMimes = Set<String>()
        for fmt in formatsArray {
            try rejectExtra(fmt, allowed: Set(["mime", "size", "sha256", "data"]))
            let mime = try string(fmt, "mime")
            guard clipboardMimes.contains(mime), seenMimes.insert(mime).inserted else {
                throw SignalingError.invalidField("mime")
            }
            let size = try intInRange(fmt, "size", 0...clipboardMaxImageBytes)
            let mimeCap = (mime == "image/png") ? clipboardMaxImageBytes : clipboardMaxTextBytes
            guard size <= mimeCap else { throw SignalingError.invalidField("size") }
            let sha256 = try string(fmt, "sha256")
            guard matches(sha256, "^[0-9a-f]{64}$") else { throw SignalingError.invalidField("sha256") }
            var data: Data? = nil
            if fmt["data"] != nil {
                let dataStr = try string(fmt, "data")
                guard mime != "image/png", size <= clipboardInlineMaxBytes else {
                    throw SignalingError.invalidField("data")
                }
                data = Data(base64Encoded: dataStr)
                guard let data = data, data.count == size else {
                    throw SignalingError.invalidField("data")
                }
            }
            formats.append(ClipboardFormat(mime: mime, size: size, sha256: sha256, data: data))
        }
        let chunkCounts = try intArray(json, "chunk_counts",
                                       count: formats.count, range: 0...10_000)
        var totalChunks = 0
        for (i, fmt) in formats.enumerated() {
            if fmt.data != nil {
                guard chunkCounts[i] == 0 else {
                    throw SignalingError.invalidField("chunk_counts")
                }
            } else {
                guard fmt.size > 0,
                      chunkCounts[i] == expectedChunkCount(size: fmt.size) else {
                    throw SignalingError.invalidField("chunk_counts")
                }
                totalChunks += chunkCounts[i]
            }
        }
        guard totalChunks <= 10_000 else {
            throw SignalingError.invalidField("chunk_counts")
        }
        let sessionId = try? optionalString(json, "session_id")
        return .clipboardSync(ClipboardSync(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: sessionId,
            clipId: clipId,
            origin: origin,
            formats: formats,
            chunkCounts: chunkCounts
        ))
    }

    private static func expectedChunkCount(size: Int) -> Int {
        guard size > 0 else { return 0 }
        return (size + clipboardChunkBytes - 1) / clipboardChunkBytes
    }

    private static func parseClipboardChunk(_ json: [String: Any]) throws -> SignalingMessage {
        try rejectExtra(json, allowed: Set(["type", "version", "device_id", "session_id", "clip_id", "format_index", "index", "total", "data", "sha256"]))
        let clipId = try string(json, "clip_id")
        guard matches(clipId, "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$") else {
            throw SignalingError.invalidField("clip_id")
        }
        let formatIndex = try intInRange(json, "format_index", 0...(clipboardMaxFormats - 1))
        let index = try intInRange(json, "index", 0...9999)
        let total = try intInRange(json, "total", 1...10000)
        guard index < total else { throw SignalingError.invalidField("index") }
        let dataStr = try string(json, "data")
        let data = Data(base64Encoded: dataStr)
        guard let data = data, !data.isEmpty, data.count <= clipboardChunkBytes else {
            throw SignalingError.invalidField("data")
        }
        let sha256 = try string(json, "sha256")
        guard matches(sha256, "^[0-9a-f]{64}$") else { throw SignalingError.invalidField("sha256") }
        let sessionId = try? optionalString(json, "session_id")
        return .clipboardChunk(ClipboardChunk(
            version: version,
            deviceId: json["device_id"] as! String,
            sessionId: sessionId,
            clipId: clipId,
            formatIndex: formatIndex,
            index: index,
            total: total,
            data: data,
            sha256: sha256
        ))
    }

    // MARK: - Field validation

    private static func parseVideo(_ video: [String: Any]) throws -> VideoParams {
        try rejectExtra(video, allowed: Set([
            "codec", "profile", "level", "width", "height", "fps",
            "bitrate_bps", "keyframe_interval_ms",
        ]))
        return VideoParams(
            codec: try enumString(video, "codec", allowed: videoCodecs),
            profile: try enumString(video, "profile", allowed: videoProfiles),
            level: try intInRange(video, "level", 30...62),
            width: try intInRange(video, "width", 16...1920),
            height: try intInRange(video, "height", 16...1920),
            fps: try intInRange(video, "fps", 1...144),
            bitrateBps: try intInRange(video, "bitrate_bps", 100_000...50_000_000),
            keyframeIntervalMs: try intInRange(video, "keyframe_interval_ms", 0...5000)
        )
    }

    private static func parseAudio(_ audio: [String: Any]) throws -> AudioParams {
        try rejectExtra(audio, allowed: Set(["codec", "sample_rate", "channels", "bitrate_bps"]))
        let sampleRate = try intInRange(audio, "sample_rate", 0...Int.max)
        guard sampleRate == 44100 || sampleRate == 48000 else {
            throw SignalingError.invalidField("sample_rate")
        }
        return AudioParams(
            codec: try enumString(audio, "codec", allowed: audioCodecs),
            sampleRate: sampleRate,
            channels: try intInRange(audio, "channels", 1...2),
            bitrateBps: try intInRange(audio, "bitrate_bps", 16_000...512_000)
        )
    }

    private static func validSessionId(_ json: [String: Any]) throws -> String {
        let sessionId = try string(json, "session_id")
        guard matches(sessionId, "^[A-Za-z0-9_-]{8,64}$") else {
            throw SignalingError.invalidField("session_id")
        }
        return sessionId
    }

    private static func string(_ json: [String: Any], _ key: String) throws -> String {
        guard let value = json[key] as? String else {
            if json[key] == nil { throw SignalingError.missingField(key) }
            throw SignalingError.wrongFieldType(key)
        }
        return value
    }

    private static func optionalString(_ json: [String: Any], _ key: String) throws -> String? {
        guard let raw = json[key] else { return nil }
        guard let value = raw as? String else { throw SignalingError.wrongFieldType(key) }
        return value
    }

    private static func object(_ json: [String: Any], _ key: String) throws -> [String: Any] {
        guard let value = json[key] else { throw SignalingError.missingField(key) }
        guard let object = value as? [String: Any] else { throw SignalingError.wrongFieldType(key) }
        return object
    }

    private static func enumString(_ json: [String: Any], _ key: String, allowed: Set<String>) throws -> String {
        let value = try string(json, key)
        guard allowed.contains(value) else { throw SignalingError.invalidField(key) }
        return value
    }

    private static func intInRange(_ json: [String: Any], _ key: String, _ range: ClosedRange<Int>) throws -> Int {
        guard let raw = json[key] else { throw SignalingError.missingField(key) }
        guard let value = int(raw) else { throw SignalingError.wrongFieldType(key) }
        guard range.contains(value) else { throw SignalingError.invalidField(key) }
        return value
    }

    private static func intArray(_ json: [String: Any], _ key: String,
                                 count: Int, range: ClosedRange<Int>) throws -> [Int] {
        guard let raw = json[key] else { throw SignalingError.missingField(key) }
        guard let array = raw as? [Any] else { throw SignalingError.wrongFieldType(key) }
        guard array.count == count else { throw SignalingError.invalidField(key) }
        var values: [Int] = []
        for item in array {
            guard let value = int(item) else { throw SignalingError.wrongFieldType(key) }
            guard range.contains(value) else { throw SignalingError.invalidField(key) }
            values.append(value)
        }
        return values
    }

    private static func int(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let double = number.doubleValue
        guard double.isFinite, double.rounded() == double,
              double >= Double(Int.min), double <= Double(Int.max) else { return nil }
        return Int(double)
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }
}

enum SignalingEncoder {
    static func encode(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    static func encode(_ answer: SessionAnswer) -> String? {
        encode(answer.jsonObject)
    }

    static func encode(_ request: KeyframeRequest) -> String? {
        encode(request.jsonObject)
    }

    static func encode(_ stopped: SessionStopped) -> String? {
        encode(stopped.jsonObject)
    }

    static func encode(_ failed: ConnectionFailed) -> String? {
        encode(failed.jsonObject)
    }

    static func encode(_ sync: ClipboardSync) -> String? {
        encode(sync.jsonObject)
    }

    static func encode(_ chunk: ClipboardChunk) -> String? {
        encode(chunk.jsonObject)
    }
}
