import XCTest
import CryptoKit
@testable import Mirroring

final class CertificateStoreTests: XCTestCase {
    private func testNames(_ label: String) -> CertificateStore.Names {
        let suffix = "\(label)-\(UUID().uuidString)"
        return CertificateStore.Names(
            service: "com.mirroring.macos.identity.test.\(suffix)",
            keyTag: "com.mirroring.macos.identity-key.test.\(suffix)",
            certAccount: "identity-cert-test.\(suffix)"
        )
    }

    /// Two fresh loads from Keychain give the same fingerprint.
    func testTwoFreshLoadsFromKeychainGiveSameFingerprint() throws {
        let names = testNames("stable")
        defer { CertificateStore.deleteIdentity(names: names) }

        let first = try CertificateStore.loadOrCreateIdentity(names: names)
        let firstFingerprint = CertificateStore.sha256Hex(first.der)

        let second = try CertificateStore.loadOrCreateIdentity(names: names)
        let secondFingerprint = CertificateStore.sha256Hex(second.der)

        XCTAssertEqual(firstFingerprint.count, 64)
        XCTAssertEqual(firstFingerprint, secondFingerprint,
                       "Fresh Keychain loads must produce the same certificate")
    }

    /// A Keychain read error must not create a new identity.
    func testKeychainReadErrorDoesNotCreateNewIdentity() {
        struct TestKeychainError: Error {}
        var createCalled = false

        XCTAssertThrowsError(try CertificateStore.resolveIdentity(
            loadKey: { throw TestKeychainError() },
            loadCert: { Data() },
            create: {
                createCalled = true
                throw TestKeychainError()
            }
        ))
        XCTAssertFalse(createCalled, "A non-not-found Keychain error must not generate a new identity")
    }

    /// A missing item (errSecItemNotFound) does create a new identity.
    func testItemNotFoundCreatesNewIdentity() throws {
        let names = testNames("missing")
        defer { CertificateStore.deleteIdentity(names: names) }

        let result = try CertificateStore.loadOrCreateIdentity(names: names)
        XCTAssertFalse(result.der.isEmpty)
        XCTAssertEqual(CertificateStore.sha256Hex(result.der).count, 64)
    }

    func testProductionFingerprintIs64Hex() throws {
        let fp = CertificateStore.fingerprintHex
        XCTAssertEqual(fp.count, 64)
        XCTAssertTrue(fp.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        XCTAssertEqual(CertificateStore.deviceId, String(fp.prefix(32)))
    }
}

final class VersionComparatorTests: XCTestCase {
    func testNewerVersionIsRecognized() {
        XCTAssertTrue(VersionComparator.isNewer("0.10.0", than: "0.9.0"))
        XCTAssertTrue(VersionComparator.isNewer("1.2.3", than: "1.2.2"))
        XCTAssertTrue(VersionComparator.isNewer("2.0.0", than: "1.9.9"))
        XCTAssertTrue(VersionComparator.isNewer("v0.10.0", than: "0.9.0"))
    }

    func testEqualVersionIsNotAnUpdate() {
        XCTAssertFalse(VersionComparator.isNewer("0.3.0", than: "0.3.0"))
        XCTAssertFalse(VersionComparator.isNewer("1.0.0", than: "1.0.0"))
        XCTAssertFalse(VersionComparator.isNewer("v0.3.0", than: "0.3.0"))
    }

    func testOlderVersionIsNotAnUpdate() {
        XCTAssertFalse(VersionComparator.isNewer("0.9.0", than: "0.10.0"))
        XCTAssertFalse(VersionComparator.isNewer("1.2.2", than: "1.2.3"))
    }
}
