import XCTest
import CryptoKit
@testable import Mirroring

final class CertificateFingerprintTest: XCTestCase {
    func testCertificateIsValidAndFingerprintIs64Hex() throws {
        guard let der = CertificateStore.certDer else {
            XCTFail("No certificate DER generated")
            return
        }
        // Round-trip through CertificateFactory to prove it is a real cert.
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
        _ = cert

        let fingerprint = CertificateStore.fingerprintHex
        XCTAssertEqual(fingerprint.count, 64)
        XCTAssertTrue(fingerprint.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        XCTAssertEqual(fingerprint, CertificateStore.sha256Hex(der))
    }

    func testDeviceIdIsStable() {
        let id1 = CertificateStore.deviceId
        let id2 = CertificateStore.deviceId
        XCTAssertFalse(id1.isEmpty)
        XCTAssertEqual(id1, id2)
        XCTAssertEqual(id1.count, 32)
    }
}
