import XCTest
@testable import Mirroring

final class IdentityChangeTests: XCTestCase {
    private func pumpRunLoop() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    func testMismatchRejectedOnceThenRepairReplacesRecord() {
        let persistence = InMemoryPairingPersistence()
        let store = PairingStore(persistence: persistence)
        let viewModel = PairingViewModel(
            macName: "Test Mac",
            store: store,
            macIdentity: .init(deviceId: String(repeating: "0", count: 32),
                               fingerprint: String(repeating: "0", count: 64))
        )

        let deviceId = String(repeating: "a", count: 32)
        let fingerprint1 = deviceId + String(repeating: "1", count: 32)
        let fingerprint2 = deviceId + String(repeating: "2", count: 32)

        var firstResult: (Bool, String?)?
        viewModel.consume(token: store.generateToken(), deviceId: deviceId,
                           deviceFingerprint: fingerprint1, deviceName: "Phone") {
            firstResult = ($0, $1)
        }
        pumpRunLoop()
        XCTAssertEqual(firstResult?.0, true)
        XCTAssertTrue(store.isPaired(deviceId: deviceId, fingerprint: fingerprint1))
        XCTAssertEqual(store.pairedDevicesSnapshot.count, 1)

        var changedResult: (Bool, String?)?
        viewModel.consume(token: store.generateToken(), deviceId: deviceId,
                           deviceFingerprint: fingerprint2, deviceName: "Phone") {
            changedResult = ($0, $1)
        }
        pumpRunLoop()
        XCTAssertEqual(changedResult?.0, false)
        XCTAssertEqual(changedResult?.1, "identity_changed")
        XCTAssertTrue(viewModel.identityChangedDeviceIds.contains(deviceId))
        XCTAssertTrue(store.isPaired(deviceId: deviceId, fingerprint: fingerprint1),
                      "Changed identity must not be accepted silently")

        var repairedResult: (Bool, String?)?
        viewModel.consume(token: store.generateToken(), deviceId: deviceId,
                           deviceFingerprint: fingerprint2, deviceName: "Phone") {
            repairedResult = ($0, $1)
        }
        pumpRunLoop()
        XCTAssertEqual(repairedResult?.0, true)
        XCTAssertEqual(store.pairedDevicesSnapshot.count, 1, "Re-pairing must not create duplicates")
        XCTAssertEqual(store.pairedDevicesSnapshot[deviceId]?.fingerprint, fingerprint2)
        XCTAssertFalse(viewModel.identityChangedDeviceIds.contains(deviceId))
    }
}
