import Foundation

enum TLSServerRejectionReason: String, CaseIterable {
    case noCertificate = "no_certificate"
    case unpaired = "unpaired"
    case peerFingerprintMissing = "peer_fingerprint_missing"
    case connectionFailed = "connection_failed"
    case receiveFailed = "receive_failed"
    case nonTextFrame = "non_text_frame"
    case invalidText = "invalid_text"
    case parseFailed = "parse_failed"
    case pairNoActiveCode = "pair_no_active_code"
    case pairIdentityMismatch = "pair_identity_mismatch"
    case unpairedSession = "unpaired_session"
    case unexpectedMessage = "unexpected_message"
    case delegateMissing = "delegate_missing"
    case pairReplyEncodeFailed = "pair_reply_encode_failed"
}

enum TLSServerRejectionLog {
    static func fingerprintPrefix(_ fingerprint: String?) -> String {
        guard let fingerprint, !fingerprint.isEmpty else { return "none" }
        return String(fingerprint.lowercased().prefix(8))
    }

    static func line(reason: TLSServerRejectionReason,
                     fingerprint: String?,
                     detail: String? = nil) -> String {
        let base = "TLSServer: rejection reason=\(reason.rawValue) fingerprint=\(fingerprintPrefix(fingerprint))"
        guard let detail, !detail.isEmpty else { return base }
        return "\(base) detail=\(sanitize(detail))"
    }

    private static func sanitize(_ detail: String) -> String {
        let singleLine = detail.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        let redacted = singleLine.replacingOccurrences(
            of: "(?i)\\b(token|key_hex|key|salt_hex|secret)\\s*[=:]\\s*\\S+",
            with: "$1=<redacted>",
            options: .regularExpression
        )
        return String(redacted.prefix(120))
    }
}
