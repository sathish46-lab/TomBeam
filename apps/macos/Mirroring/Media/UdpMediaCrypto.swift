import CryptoKit
import Foundation

/// AES-128-GCM crypto for UDP media packets on macOS.
///
/// Keys and per-direction salts are derived from the 32-byte media secret
/// using HKDF-SHA256 (manual implementation matching Android). The UDP
/// header (26 bytes) is transmitted in the clear and used as AAD. The
/// nonce is 4-byte direction salt + 8-byte packet counter.
final class UdpMediaCrypto {
    private let key: SymmetricKey
    private let salt: [UInt8]

    internal init(key: SymmetricKey, salt: [UInt8]) {
        self.key = key
        self.salt = salt
    }

    /// Derive per-direction key and 4-byte salt from the 32-byte media secret
    /// using HKDF-SHA256.
    /// - Parameter secret: 32-byte media secret (from session_answer.media_secret_hex)
    /// - Parameter info: context string distinguishing the direction
    ///                   ("phone-to-Mac" or "Mac-to-phone")
    static func derive(secret: [UInt8], info: String) throws -> UdpMediaCrypto {
        guard secret.count == 32 else {
            throw UdpMediaCryptoException.invalidKeyLength(secret.count)
        }
        // HKDF-Extract+Expand with zero salt (RFC 5869 default)
        let salt = [UInt8](repeating: 0, count: 32)
        let infoBytes = Array(info.utf8)
        // Derive 40 bytes: 16-byte key + 4-byte salt + 20 spare
        let derived = HkdfSha256.derive(secret: secret, salt: salt, info: infoBytes, outputByteCount: 40)
        let keyBytes = Array(derived[0..<16])
        let saltBytes = Array(derived[16..<20])
        return UdpMediaCrypto(key: SymmetricKey(data: Data(keyBytes)), salt: saltBytes)
    }

    /// Seal: encrypt payload, authenticate header as AAD.
    /// Returns headerBytes + ciphertext + 16-byte GCM tag.
    func seal(headerBytes: [UInt8], payload: [UInt8], counter: UInt64) throws -> [UInt8] {
        guard payload.count <= 1158 else {
            throw UdpMediaCryptoException.payloadTooLarge(payload.count)
        }
        let nonce = try buildNonce(counter: counter)
        let sealed = try AES.GCM.seal(
            Data(payload),
            using: key,
            nonce: nonce,
            authenticating: Data(headerBytes)
        )
        return headerBytes + Array(sealed.ciphertext) + Array(sealed.tag)
    }

    /// Open: verify GCM tag, decrypt payload.
    /// The header (first 26 bytes of datagram) is extracted and used as AAD.
    func open(datagram: [UInt8]) throws -> [UInt8] {
        guard datagram.count >= UdpMediaHeader.headerSize + 16 else {
            throw UdpMediaCryptoException.truncatedDatagram
        }
        let headerBytes = Array(datagram[0..<UdpMediaHeader.headerSize])
        let ciphertextStart = UdpMediaHeader.headerSize
        let ciphertext = Array(datagram[ciphertextStart..<datagram.count - 16])
        let tag = Array(datagram[datagram.count - 16..<datagram.count])
        let nonce = try buildNonce(counter: readCounter(from: headerBytes))
        let box = try AES.GCM.SealedBox(
            nonce: nonce,
            ciphertext: Data(ciphertext),
            tag: Data(tag)
        )
        return try Array(AES.GCM.open(box, using: key, authenticating: Data(headerBytes)))
    }

    private func buildNonce(counter: UInt64) throws -> AES.GCM.Nonce {
        var nonce = [UInt8](repeating: 0, count: 12)
        nonce[0] = salt[0]
        nonce[1] = salt[1]
        nonce[2] = salt[2]
        nonce[3] = salt[3]
        // counter is 8 bytes big-endian, fills nonce[4..11]
        nonce[4] = UInt8((counter >> 56) & 0xFF)
        nonce[5] = UInt8((counter >> 48) & 0xFF)
        nonce[6] = UInt8((counter >> 40) & 0xFF)
        nonce[7] = UInt8((counter >> 32) & 0xFF)
        nonce[8] = UInt8((counter >> 24) & 0xFF)
        nonce[9] = UInt8((counter >> 16) & 0xFF)
        nonce[10] = UInt8((counter >> 8) & 0xFF)
        nonce[11] = UInt8(counter & 0xFF)
        return try AES.GCM.Nonce(data: Data(nonce))
    }

    private func readCounter(from headerBytes: [UInt8]) -> UInt64 {
        guard headerBytes.count >= 26 else { return 0 }
        var counter: UInt64 = 0
        for i in 0..<8 {
            counter = (counter << 8) | UInt64(headerBytes[18 + i])
        }
        return counter
    }
}

enum UdpMediaCryptoException: Error {
    case invalidKeyLength(Int)
    case payloadTooLarge(Int)
    case truncatedDatagram
    case authenticationFailed
}
