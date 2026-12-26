import CommonCrypto
import Foundation

/// HKDF-SHA256 implemented by hand per RFC 5869 using CommonCrypto HMAC-SHA256.
/// Mirrors the Android HkdfSha256 implementation so both platforms derive
/// identical keys from the same secret.
enum HkdfSha256 {
    private static let HASH_LEN = 32 // SHA-256 output size in bytes

    /// RFC 5869 Extract: PRK = HMAC-Hash(salt, IKM)
    private static func extract(salt: [UInt8], ikm: [UInt8]) -> [UInt8] {
        return hmacSha256(key: salt, data: ikm)
    }

    /// RFC 5869 Expand: OKM = T(1) || T(2) || ... where T(i) = HMAC-Hash(PRK, T(i-1) || info || i)
    private static func expand(prk: [UInt8], info: [UInt8], length: Int) -> [UInt8] {
        let numBlocks = (length + HASH_LEN - 1) / HASH_LEN
        var result = [UInt8](repeating: 0, count: numBlocks * HASH_LEN)
        var tPrev = [UInt8]()
        for i in 1...numBlocks {
            var tInput = [UInt8]()
            tInput.append(contentsOf: tPrev)
            tInput.append(contentsOf: info)
            tInput.append(UInt8(i))
            let t = hmacSha256(key: prk, data: tInput)
            let copyLen = min(HASH_LEN, length - (i - 1) * HASH_LEN)
            result.replaceSubrange((i - 1) * HASH_LEN..<(i - 1) * HASH_LEN + copyLen, with: t[0..<copyLen])
            tPrev = t
        }
        return Array(result[0..<length])
    }

    /// Derive keying material from IKM using HKDF-SHA256.
    /// - Parameter secret: input key material
    /// - Parameter salt: salt bytes (may be empty array for no salt)
    /// - Parameter info: context/application specific information
    /// - Parameter outputByteCount: desired output length in bytes
    static func derive(secret: [UInt8], salt: [UInt8], info: [UInt8], outputByteCount: Int) -> [UInt8] {
        let prk = extract(salt: salt, ikm: secret)
        return expand(prk: prk, info: info, length: outputByteCount)
    }

    private static func hmacSha256(key: [UInt8], data: [UInt8]) -> [UInt8] {
        var macOut = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        key.withUnsafeBufferPointer { keyPtr in
            data.withUnsafeBufferPointer { dataPtr in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA256),
                    keyPtr.baseAddress, keyPtr.count,
                    dataPtr.baseAddress, dataPtr.count,
                    &macOut
                )
            }
        }
        return macOut
    }

    // MARK: - RFC 5869 test vectors

    /// Test Case 1: IKM = 0x0b * 22, salt = 0x000102...0c, info = 0xf0f1...f9, L = 42
    static let rfc5869TestIKM = [UInt8](repeating: 0x0b, count: 22)
    static let rfc5869TestSalt: [UInt8] = [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c]
    static let rfc5869TestInfo: [UInt8] = [0xf0, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9]
    static let rfc5869TestOutputLen = 42
    static let rfc5869TestOKM: [UInt8] = [
        0x3c, 0xb2, 0x5f, 0x25, 0xfa, 0xac, 0xd5, 0x7a, 0x90, 0x43, 0x4f, 0x64, 0xd0, 0x36, 0x2f, 0x2a,
        0x2d, 0x2d, 0x0a, 0x90, 0xcf, 0x1a, 0x5a, 0x4c, 0x5d, 0xb0, 0x2d, 0x56, 0xec, 0xc4, 0xc5, 0xbf,
        0x34, 0x00, 0x72, 0x08, 0xd5, 0xb8, 0x87, 0x18, 0x58, 0x65,
    ]

    /// Decode a lowercase-hex string to bytes.
    static func hexToData(_ hex: String) -> [UInt8]? {
        guard hex.count % 2 == 0 else { return nil }
        var data = [UInt8]()
        data.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}
