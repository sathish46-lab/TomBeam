import XCTest
@testable import Mirroring

final class CheckCodeTest: XCTestCase {
    private let fingerprint = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"

    func testCheckCodeFixedVector() {
        let token = "AbCdEf1234567890AbCdEf1234567890AbCdEf1234567890AbCdEf12"
        XCTAssertEqual(CheckCode.make(token: token, fingerprint: fingerprint), "547-816-008")
    }

    func testCheckCodeZeroPadded() {
        // 68044562 -> zero-padded to 068044562 -> grouped 068-044-562
        XCTAssertEqual(CheckCode.make(token: "tok-44", fingerprint: fingerprint), "068-044-562")
    }

    func testCheckCodeGrouping() {
        XCTAssertEqual(CheckCode.make(token: "vec-0", fingerprint: fingerprint), "261-644-649")
        XCTAssertEqual(CheckCode.make(token: "vec-1", fingerprint: fingerprint), "500-556-823")
    }

    func testCheckCodeIsNineDigitsGroupedThreeThreeThree() {
        let code = CheckCode.make(token: "any-token", fingerprint: fingerprint)
        let parts = code.split(separator: "-")
        XCTAssertEqual(parts.count, 3)
        XCTAssertTrue(parts.allSatisfy { $0.count == 3 })
        XCTAssertTrue(code.allSatisfy { $0.isNumber || $0 == "-" })
    }

    func testCheckCodeDeterministic() {
        let token = "deterministic-token"
        XCTAssertEqual(CheckCode.make(token: token, fingerprint: fingerprint),
                       CheckCode.make(token: token, fingerprint: fingerprint))
    }
}
