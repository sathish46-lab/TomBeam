import XCTest
@testable import Mirroring

final class USBDeviceManagerTest: XCTestCase {

    private var mock: MockAdbClient!
    private var manager: USBDeviceManager!

    override func tearDown() {
        manager = nil
        mock = nil
        super.tearDown()
    }

    func testIsAdbAvailableReflectsExplicitPath() {
        manager = USBDeviceManager(adbPath: "/fake/adb", client: MockAdbClient())
        XCTAssertTrue(manager.isAdbAvailable)

        // locateAdb, when it returns a path, must return an executable candidate.
        if let found = USBDeviceManager.locateAdb() {
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: found),
                          "located adb must be executable: \(found)")
        }
    }

    func testReverseTunnelEstablishedForAuthorizedDevice() {
        mock = MockAdbClient()
        manager = USBDeviceManager(adbPath: "/fake/adb", client: mock)
        manager.startTracking()

        // Let the track-devices task register the output handler.
        waitFor { self.mock.trackHandler != nil }

        // Simulate an authorized Android device appearing over USB.
        self.mock.simulate(serial: "ABC123def", state: .device)

        waitFor { !self.mock.reverseCalls.isEmpty }
        waitFor { self.manager.reverseTunnelActive }

        // adb reverse must target the fixed TLS port on the device -> Mac.
        XCTAssertTrue(mock.reverseCalls.contains { $0.contains("-s ABC123def reverse tcp:18080 tcp:18080") },
                      "unexpected reverse calls: \(mock.reverseCalls)")
        XCTAssertTrue(manager.devices.contains { $0.serial == "ABC123def" && $0.state == .device &&
            $0.reverseTunnelActive })
    }

    func testUnauthorizedDeviceDoesNotOpenTunnel() {
        mock = MockAdbClient()
        manager = USBDeviceManager(adbPath: "/fake/adb", client: mock)
        manager.startTracking()
        waitFor { self.mock.trackHandler != nil }

        mock.simulate(serial: "UNAUTH1", state: .unauthorized)

        waitFor { self.manager.devices.contains { $0.serial == "UNAUTH1" } }

        XCTAssertTrue(mock.reverseCalls.isEmpty, "reverse must not be established for unauthorized device: \(mock.reverseCalls)")
        XCTAssertFalse(manager.reverseTunnelActive)
    }

    func testDeviceDisconnectRemovesReverse() {
        mock = MockAdbClient()
        manager = USBDeviceManager(adbPath: "/fake/adb", client: mock)
        manager.startTracking()
        waitFor { self.mock.trackHandler != nil }

        mock.simulate(serial: "DISCONNECT", state: .device)
        waitFor { self.manager.reverseTunnelActive }

        mock.simulate(serial: "DISCONNECT", state: .offline)
        waitFor { !self.mock.reverseRemoveCalls.isEmpty }
        waitFor { !self.manager.reverseTunnelActive }

        XCTAssertTrue(mock.reverseRemoveCalls.contains { $0.contains("--remove tcp:18080") },
                      "unexpected remove calls: \(mock.reverseRemoveCalls)")
        XCTAssertFalse(manager.reverseTunnelActive)
    }

    func testDeviceReappearReestablishesReverse() {
        mock = MockAdbClient()
        manager = USBDeviceManager(adbPath: "/fake/adb", client: mock)
        manager.startTracking()

        waitFor { self.mock.trackHandler != nil }

        mock.simulate(serial: "REAPPEAR", state: .device)
        waitFor { self.manager.reverseTunnelActive }
        let firstReverseCount = self.mock.reverseCalls.count

        mock.simulate(serial: "REAPPEAR", state: .offline)
        waitFor { !self.manager.reverseTunnelActive }

        mock.simulate(serial: "REAPPEAR", state: .device)
        waitFor { self.mock.reverseCalls.count > firstReverseCount }
        waitFor { self.manager.reverseTunnelActive }

        XCTAssertTrue(mock.reverseCalls.contains { $0.contains("-s REAPPEAR reverse tcp:18080 tcp:18080") })
        XCTAssertEqual(mock.reverseCalls.filter { $0.contains("-s REAPPEAR reverse tcp:18080 tcp:18080") }.count, 2)
        XCTAssertTrue(manager.devices.contains { $0.serial == "REAPPEAR" && $0.state == .device &&
            $0.reverseTunnelActive })
    }

    /// Polls the main run loop until `condition` is true or `timeout` elapses.
    private func waitFor(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3.0) {
        let exp = expectation(description: "waitFor condition")
        var attempts = 0
        let maxAttempts = Int(timeout * 100)
        func check() {
            if condition() {
                exp.fulfill()
                return
            }
            attempts += 1
            if attempts >= maxAttempts {
                exp.fulfill()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { check() }
            }
        }
        check()
        wait(for: [exp], timeout: timeout)
    }
}

final class MockAdbClient: AdbClient {
    private(set) var reverseCalls: [String] = []
    private(set) var reverseRemoveCalls: [String] = []
    private(set) var trackDeviceEvents: [(String, USBDeviceManager.AdbDeviceState)] = []
    var trackHandler: ((String, USBDeviceManager.AdbDeviceState) -> Void)?

    func runTrackDevices(adbPath: String,
                         outputHandler: @escaping (String, USBDeviceManager.AdbDeviceState) -> Void) {
        trackHandler = outputHandler
    }

    func stopTrackDevices() {}

    func runReverse(adbPath: String, serial: String, port: Int) -> Bool {
        reverseCalls.append("\(adbPath) -s \(serial) reverse tcp:\(port) tcp:\(port)")
        return true
    }

    func runReverseRemove(adbPath: String, serial: String, port: Int) -> Bool {
        reverseRemoveCalls.append("\(adbPath) -s \(serial) reverse --remove tcp:\(port)")
        return true
    }

    func runDevices(adbPath: String) -> [(serial: String, state: String)] {
        trackDeviceEvents.compactMap { serial, state in
            state == .device ? (serial, "device") : nil
        }
    }

    func simulate(serial: String, state: USBDeviceManager.AdbDeviceState) {
        trackDeviceEvents.append((serial, state))
        trackHandler?(serial, state)
    }
}
