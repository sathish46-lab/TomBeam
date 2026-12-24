import CryptoKit
import Foundation

/// Derives the 9-digit check code shown under the QR code on the Mac and on
/// the Android phone after a successful scan, so the two can confirm they
/// scanned the same code.
///
/// Algorithm: SHA-256(token bytes || certificate fingerprint bytes), take the
/// first 8 bytes as a big-endian unsigned 64-bit integer, mod 1_000_000_000,
/// zero-padded to 9 digits, grouped 3-3-3.
enum CheckCode {
    static func make(token: String, fingerprint: String) -> String {
        let data = Data(token.utf8) + Data(fingerprint.utf8)
        let hash = SHA256.hash(data: data)
        var value: UInt64 = 0
        for byte in hash.prefix(8) {
            value = (value << 8) | UInt64(byte)
        }
        let code = value % 1_000_000_000
        let digits = String(code)
        let padded = String(repeating: "0", count: max(0, 9 - digits.count)) + digits
        return grouped(padded)
    }

    private static func grouped(_ digits: String) -> String {
        let i3 = digits.index(digits.startIndex, offsetBy: 3)
        let i6 = digits.index(digits.startIndex, offsetBy: 6)
        return "\(digits[..<i3])-\(digits[i3..<i6])-\(digits[i6...])"
    }
}
