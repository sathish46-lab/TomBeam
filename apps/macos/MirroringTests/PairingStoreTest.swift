import XCTest
@testable import Mirroring

final class PairingStoreTest: XCTestCase {
    func testGenerateAndConsumeToken() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let token = store.generateToken()
        XCTAssertFalse(token.isEmpty)
        XCTAssertFalse(store.isLocked())

        switch store.consumeToken(token) {
        case .accepted: break
        case .rejected(let reason, _):
            XCTFail("Token should be accepted, got rejection: \(reason)")
        }
    }

    func testTokenSingleUse() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let token = store.generateToken()
        switch store.consumeToken(token) {
        case .accepted: break
        case .rejected: XCTFail("First use should be accepted")
        }
        switch store.consumeToken(token) {
        case .accepted: XCTFail("Reused token should be rejected")
        case .rejected(let reason, _):
            XCTAssertEqual(reason, .reused)
        }
    }

    func testLockoutAtFiveFailures() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let goodToken = store.generateToken()
        for i in 0..<4 {
            switch store.consumeToken("bad-token-\(i)") {
            case .accepted: XCTFail("Bad token should be rejected")
            case .rejected(let reason, _):
                XCTAssertEqual(reason, .unknown)
            }
        }
        XCTAssertFalse(store.isLocked())
        XCTAssertEqual(store.failureCount, 4)

        switch store.consumeToken("bad-token-5") {
        case .accepted: XCTFail("Should be locked after 5 failures")
        case .rejected(let reason, let nowLocked):
            XCTAssertEqual(reason, .unknown)
            XCTAssertTrue(nowLocked)
            XCTAssertTrue(store.isLocked())
        }

        switch store.consumeToken(goodToken) {
        case .accepted: XCTFail("Should be rejected while locked")
        case .rejected(let reason, _):
            XCTAssertEqual(reason, .locked)
        }
    }

    func testResetFailures() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        for i in 0..<5 {
            _ = store.consumeToken("bad-\(i)")
        }
        XCTAssertTrue(store.isLocked())
        store.resetFailures()
        XCTAssertFalse(store.isLocked())
        XCTAssertEqual(store.failureCount, 0)
    }

    func testPairedDeviceTracking() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let fp = "ab" + String(repeating: "c", count: 62)
        store.addPairedDevice(deviceId: "dev-1", name: "Phone", platform: "android", fingerprint: fp)
        XCTAssertTrue(store.isPaired(deviceId: "dev-1", fingerprint: fp))
        XCTAssertFalse(store.isPaired(deviceId: "dev-1", fingerprint: "00" + String(repeating: "c", count: 62)))
        XCTAssertTrue(store.removePairedDevice(deviceId: "dev-1"))
        XCTAssertFalse(store.isPaired(deviceId: "dev-1", fingerprint: fp))
        XCTAssertFalse(store.removePairedDevice(deviceId: "dev-1"))
    }

    private let fingerprint = "00" + String(repeating: "a", count: 62)

    func testConsumeCheckCodeAcceptsActiveToken() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let token = store.generateToken()
        let code = CheckCode.make(token: token, fingerprint: fingerprint)
        switch store.consumeCheckCode(code, fingerprint: fingerprint) {
        case .accepted: break
        case .rejected(let reason, _):
            XCTFail("Check code should be accepted, got \(reason)")
        }
    }

    func testConsumeCheckCodeAcceptsPlainDigits() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let token = store.generateToken()
        let plain = CheckCode.make(token: token, fingerprint: fingerprint).filter { $0.isNumber }
        switch store.consumeCheckCode(plain, fingerprint: fingerprint) {
        case .accepted: break
        case .rejected(let reason, _):
            XCTFail("Plain digits should be accepted, got \(reason)")
        }
    }

    func testConsumeCheckCodeSingleUse() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let token = store.generateToken()
        let code = CheckCode.make(token: token, fingerprint: fingerprint)
        _ = store.consumeCheckCode(code, fingerprint: fingerprint)
        switch store.consumeCheckCode(code, fingerprint: fingerprint) {
        case .accepted: XCTFail("Reused check code should be rejected")
        case .rejected(let reason, _):
            XCTAssertEqual(reason, .reused)
        }
    }

    func testConsumeCheckCodeRejectsWrongCode() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let token = store.generateToken()
        let right = CheckCode.make(token: token, fingerprint: fingerprint)
        let wrong = right == "000-000-000" ? "111-111-111" : "000-000-000"
        switch store.consumeCheckCode(wrong, fingerprint: fingerprint) {
        case .accepted: XCTFail("Wrong check code should be rejected")
        case .rejected(let reason, _):
            XCTAssertEqual(reason, .unknown)
        }
        XCTAssertEqual(store.failureCount, 1)
    }

    func testConsumeCheckCodeRejectsWrongFingerprint() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        let token = store.generateToken()
        let code = CheckCode.make(token: token, fingerprint: fingerprint)
        let otherFingerprint = "11" + String(repeating: "b", count: 62)
        switch store.consumeCheckCode(code, fingerprint: otherFingerprint) {
        case .accepted: XCTFail("Check code for a different fingerprint should be rejected")
        case .rejected(let reason, _):
            XCTAssertEqual(reason, .unknown)
        }
    }

    func testConsumeCheckCodeLockout() {
        let store = PairingStore(persistence: InMemoryPairingPersistence())
        _ = store.generateToken()
        for _ in 0..<5 {
            _ = store.consumeCheckCode("000-000-000", fingerprint: fingerprint)
        }
        XCTAssertTrue(store.isLocked())
        switch store.consumeCheckCode("000-000-000", fingerprint: fingerprint) {
        case .accepted: XCTFail("Should be locked")
        case .rejected(let reason, _):
            XCTAssertEqual(reason, .locked)
        }
    }

    func testFilePersistenceSurvivesReload() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MirroringPairingTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("paired-devices.json")

        let first = PairingStore(persistence: FilePairingPersistence(fileURL: fileURL))
        first.addPairedDevice(deviceId: "abc123", name: "Phone", platform: "android", fingerprint: "AABBCC")

        let reloaded = PairingStore(persistence: FilePairingPersistence(fileURL: fileURL))
        XCTAssertTrue(reloaded.isPaired(deviceId: "abc123", fingerprint: "aabbcc"))
        XCTAssertEqual(reloaded.pairedDevicesSnapshot["abc123"]?.name, "Phone")
    }
}
