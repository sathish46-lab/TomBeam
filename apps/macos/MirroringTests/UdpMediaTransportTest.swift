import XCTest
import CryptoKit
@testable import Mirroring

final class UdpMediaTransportTest: XCTestCase {

    private let keyHex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    private let saltHex = "a1b2c3d4"

    // ---- HKDF-SHA256 RFC 5869 test vectors ----

    func testHkdfRfc5869TestVector1() throws {
        let ikm = UdpMediaTransportTest.rfc5869TestIKM
        let salt = UdpMediaTransportTest.rfc5869TestSalt
        let info = UdpMediaTransportTest.rfc5869TestInfo
        let okm = try HkdfSha256.derive(secret: ikm, salt: salt, info: info, outputByteCount: UdpMediaTransportTest.rfc5869TestOutputLen)
        XCTAssertEqual(okm, UdpMediaTransportTest.rfc5869TestOKM)
    }

    // ---- UdpMediaHeader round-trip ----

    func testUdpMediaHeaderRoundTrip() throws {
        let original = UdpMediaHeader(
            flags: UdpMediaHeader.flagKey | UdpMediaHeader.flagLast,
            frameId: 0x12345678,
            packetIndex: 3,
            packetCount: 7,
            captureTimeUs: 12345678901234,
            counter: 42,
        )
        let encoded = original.encode()
        XCTAssertEqual(encoded.count, UdpMediaHeader.headerSize)
        XCTAssertEqual(encoded[0], 1)
        XCTAssertEqual(encoded[1], UdpMediaHeader.flagKey | UdpMediaHeader.flagLast)
        let decoded = try UdpMediaHeader.decode(encoded)
        XCTAssertEqual(decoded, original)
    }

    func testUdpMediaHeaderRejectsBadVersion() throws {
        let header = UdpMediaHeader(
            flags: 0, frameId: 1, packetIndex: 0, packetCount: 1,
            captureTimeUs: 0, counter: 0,
        )
        var encoded = header.encode()
        encoded[0] = 2 // bad version
        XCTAssertThrowsError(try UdpMediaHeader.decode(encoded))
    }

    func testUdpMediaHeaderRejectsTruncated() throws {
        XCTAssertThrowsError(try UdpMediaHeader.decode([UInt8](repeating: 0, count: 10)))
    }

    // ---- UdpMediaCrypto seal/open round-trip ----

    func testUdpMediaCryptoRoundTrip() throws {
        let keyBytes = Array(HkdfSha256.hexToData(keyHex)!.prefix(16))
        let saltBytes = Array(HkdfSha256.hexToData(saltHex)!.prefix(4))
        let crypto = try UdpMediaCrypto(key: SymmetricKey(data: Data(keyBytes)), salt: saltBytes)
        let payload = (0..<321).map { UInt8($0 & 0xFF) }
        let header = UdpMediaHeader(
            flags: UdpMediaHeader.flagKey,
            frameId: 1,
            packetIndex: 0,
            packetCount: 1,
            captureTimeUs: 90000,
            counter: 1,
        )
        let headerBytes = header.encode()
        let sealed = try crypto.seal(headerBytes: headerBytes, payload: payload, counter: header.counter)
        XCTAssertEqual(sealed.count, UdpMediaHeader.headerSize + payload.count + 16)
        // Header portion of sealed must match original header
        let headerFromSealed = Array(sealed[0..<UdpMediaHeader.headerSize])
        XCTAssertEqual(headerFromSealed, headerBytes)
        let opened = try crypto.open(datagram: sealed)
        XCTAssertEqual(opened, payload)
    }

    // ---- Security: tampered header fails ----

    func testUdpMediaCryptoTamperedHeaderFails() throws {
        let keyBytes = Array(HkdfSha256.hexToData(keyHex)!.prefix(16))
        let saltBytes = Array(HkdfSha256.hexToData(saltHex)!.prefix(4))
        let crypto = try UdpMediaCrypto(key: SymmetricKey(data: Data(keyBytes)), salt: saltBytes)
        let payload = [UInt8](repeating: 0x42, count: 100)
        let header = UdpMediaHeader(
            flags: 0, frameId: 1, packetIndex: 0, packetCount: 1,
            captureTimeUs: 90000, counter: 1,
        )
        let headerBytes = header.encode()
        let sealed = try crypto.seal(headerBytes: headerBytes, payload: payload, counter: header.counter)
        // Flip a header bit (byte 5 = part of frame_id)
        var tampered = sealed
        tampered[5] ^= 0x01
        XCTAssertThrowsError(try crypto.open(datagram: tampered))
    }

    // ---- Security: wrong key fails ----

    func testUdpMediaCryptoWrongKeyFails() throws {
        let keyBytes = Array(HkdfSha256.hexToData(keyHex)!.prefix(16))
        let saltBytes = Array(HkdfSha256.hexToData(saltHex)!.prefix(4))
        let crypto = try UdpMediaCrypto(key: SymmetricKey(data: Data(keyBytes)), salt: saltBytes)
        let wrongKeyBytes = Array(HkdfSha256.hexToData(String(repeating: "ff", count: 32))!.prefix(16))
        let wrongCrypto = try UdpMediaCrypto(key: SymmetricKey(data: Data(wrongKeyBytes)), salt: saltBytes)
        let payload = [UInt8](repeating: 0x42, count: 100)
        let header = UdpMediaHeader(
            flags: 0, frameId: 1, packetIndex: 0, packetCount: 1,
            captureTimeUs: 90000, counter: 1,
        )
        let headerBytes = header.encode()
        let sealed = try crypto.seal(headerBytes: headerBytes, payload: payload, counter: header.counter)
        XCTAssertThrowsError(try wrongCrypto.open(datagram: sealed))
    }

    // ---- Security: unencrypted (no GCM tag) refused ----

    func testUdpMediaCryptoNoTagRefused() throws {
        let keyBytes = Array(HkdfSha256.hexToData(keyHex)!.prefix(16))
        let saltBytes = Array(HkdfSha256.hexToData(saltHex)!.prefix(4))
        let crypto = try UdpMediaCrypto(key: SymmetricKey(data: Data(keyBytes)), salt: saltBytes)
        let header = UdpMediaHeader(
            flags: 0, frameId: 1, packetIndex: 0, packetCount: 1,
            captureTimeUs: 90000, counter: 1,
        )
        let headerBytes = header.encode()
        let payload = [UInt8](repeating: 0x42, count: 100)
        // Datagram with header + payload but no GCM tag
        let noTag = headerBytes + payload
        XCTAssertThrowsError(try crypto.open(datagram: noTag))
    }

    // ---- Replay window: duplicate rejected ----

    func testReplayWindowRejectsDuplicates() throws {
        let window = ReplayWindow(windowSize: 128)
        XCTAssertTrue(window.accept(1000))
        XCTAssertFalse(window.accept(1000)) // duplicate
        XCTAssertTrue(window.accept(1001))
        XCTAssertTrue(window.accept(999)) // out of order but in window
        XCTAssertFalse(window.accept(999)) // now duplicate
        XCTAssertTrue(window.accept(1130)) // jump ahead
        XCTAssertFalse(window.accept(1000)) // now too old (130 > 128 window)
    }

    // ---- Cross-platform key derivation ----
    // Same secret + same info => identical key bytes on Android and macOS.
    func testHkdfDerivePhoneToMacProducesStableKey() throws {
        let secret = HkdfSha256.hexToData(keyHex)!
        let info = Array("phone-to-Mac".utf8)
        let derived = try HkdfSha256.derive(secret: secret, salt: [UInt8](repeating: 0, count: 32), info: info, outputByteCount: 40)
        XCTAssertEqual(derived.count, 40)
        let key = Array(derived[0..<16])
        let derivedSalt = Array(derived[16..<20])
        XCTAssertEqual(key.count, 16)
        XCTAssertEqual(derivedSalt.count, 4)
        // Determinism: same inputs always give same outputs
        let derivedAgain = try HkdfSha256.derive(secret: secret, salt: [UInt8](repeating: 0, count: 32), info: info, outputByteCount: 40)
        XCTAssertEqual(derived, derivedAgain)
    }

    func testHkdfDeriveMacToPhoneProducesDifferentKey() throws {
        let secret = HkdfSha256.hexToData(keyHex)!
        let phoneToMac = try HkdfSha256.derive(secret: secret, salt: [UInt8](repeating: 0, count: 32), info: Array("phone-to-Mac".utf8), outputByteCount: 16)
        let macToPhone = try HkdfSha256.derive(secret: secret, salt: [UInt8](repeating: 0, count: 32), info: Array("Mac-to-phone".utf8), outputByteCount: 16)
        XCTAssertNotEqual(phoneToMac, macToPhone)
    }

    // MARK: - RFC 5869 test vectors (mirrored from Android HkdfSha256)

    private static let rfc5869TestIKM: [UInt8] = [UInt8](repeating: 0x0b, count: 22)
    private static let rfc5869TestSalt: [UInt8] = [
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c,
    ]
    private static let rfc5869TestInfo: [UInt8] = [
        0xf0, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9,
    ]
    private static let rfc5869TestOutputLen = 42
    private static let rfc5869TestOKM: [UInt8] = [
        0x3c, 0xb2, 0x5f, 0x25, 0xfa, 0xac, 0xd5, 0x7a, 0x90, 0x43, 0x4f, 0x64, 0xd0, 0x36, 0x2f, 0x2a,
        0x2d, 0x2d, 0x0a, 0x90, 0xcf, 0x1a, 0x5a, 0x4c, 0x5d, 0xb0, 0x2d, 0x56, 0xec, 0xc4, 0xc5, 0xbf,
        0x34, 0x00, 0x72, 0x08, 0xd5, 0xb8, 0x87, 0x18, 0x58, 0x65,
    ]
}
