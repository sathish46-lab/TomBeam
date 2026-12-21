import XCTest
@testable import Mirroring

final class PairingStoreTest: XCTestCase {
    func testGenerateAndConsumeToken() {
        let store = PairingStore()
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
        let store = PairingStore()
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
        let store = PairingStore()
        for i in 0..<4 {
            switch store.consumeToken("bad-token-\(i)") {
            case .accepted: XCTFail("Bad token should be rejected")
            case .rejected(let reason, _):
                XCTAssertEqual(reason, .unknown)
            }
        }
        XCTAssertFalse(store.isLocked())
        XCTAssertEqual(store.failureCount(), 4)

        switch store.consumeToken("bad-token-5") {
        case .accepted: XCTFail("Should be locked after 5 failures")
        case .rejected(let reason, let nowLocked):
            XCTAssertEqual(reason, .unknown)
            XCTAssertTrue(nowLocked)
            XCTAssertTrue(store.isLocked())
        }

        let goodToken = store.generateToken()
        switch store.consumeToken(goodToken) {
        case .accepted: XCTFail("Should be rejected while locked")
        case .rejected(let reason, _):
            XCTAssertEqual(reason, .locked)
        }
    }

    func testResetFailures() {
        let store = PairingStore()
        for i in 0..<5 {
            _ = store.consumeToken("bad-\(i)")
        }
        XCTAssertTrue(store.isLocked())
        store.resetFailures()
        XCTAssertFalse(store.isLocked())
        XCTAssertEqual(store.failureCount(), 0)
    }

    func testPairedDeviceTracking() {
        let store = PairingStore()
        let fp = "ab" + String(repeating: "c", count: 62)
        store.addPairedDevice(deviceId: "dev-1", name: "Phone", platform: "android", fingerprint: fp)
        XCTAssertTrue(store.isPaired(deviceId: "dev-1", fingerprint: fp))
        XCTAssertFalse(store.isPaired(deviceId: "dev-1", fingerprint: "00" + String(repeating: "c", count: 62)))
        XCTAssertTrue(store.removePairedDevice(deviceId: "dev-1"))
        XCTAssertFalse(store.isPaired(deviceId: "dev-1", fingerprint: fp))
        XCTAssertFalse(store.removePairedDevice(deviceId: "dev-1"))
    }
}
