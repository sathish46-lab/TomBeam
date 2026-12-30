import XCTest
@testable import Mirroring

final class PhonePresenceDiscoveryTest: XCTestCase {

    func testDeviceIdsFromTXTRecords() {
        let id = "aabbccddeeff00112233445566778899"
        let ids = PhonePresenceDiscovery.deviceIds(fromTXTRecords: [
            ["device_id": id.uppercased()],
            ["device_id": "  \(id)  "],
            ["device_id": "not-a-device-id"],
            ["other": id],
            [:],
        ])
        XCTAssertEqual(ids, [id])
    }

    func testDeviceIdsRejectsNonHexIDs() {
        let ids = PhonePresenceDiscovery.deviceIds(fromTXTRecords: [
            ["device_id": "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"],
            ["device_id": "aabbccddeeff0011223344556677889"],
        ])
        XCTAssertTrue(ids.isEmpty)
    }
}
