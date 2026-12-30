import XCTest
@testable import Mirroring

final class AppLinksTests: XCTestCase {
    func testPrivacyPolicyURLIsValidHttpsWithHost() {
        let url = AppLinks.privacyPolicyURL
        XCTAssertEqual(url.scheme, "https")
        XCTAssertNotNil(url.host)
        XCTAssertFalse(url.host!.isEmpty)
    }
}
