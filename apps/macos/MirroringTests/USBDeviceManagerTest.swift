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

    func testWirelessAdbDeviceIsNotTreatedAsUSB() {
        mock = MockAdbClient()
        manager = USBDeviceManager(adbPath: "/fake/adb", client: mock)
        manager.startTracking()
        waitFor { self.mock.trackHandler != nil }

        let serial = "adb-0008634A8000305-zO0yC3._adb-tls-connect._tcp"
        mock.simulate(serial: serial, state: .device)

        // Non-USB transports must not trigger a reverse tunnel. A stale
        // reverse (if any) is removed instead.
        waitFor { !self.mock.reverseRemoveCalls.isEmpty }
        XCTAssertFalse(manager.devices.contains { $0.serial == serial },
                       "wireless debugging device must not be listed as USB")
        XCTAssertTrue(mock.reverseCalls.isEmpty,
                      "no reverse created for wireless device: \(mock.reverseCalls)")
        XCTAssertFalse(manager.reverseTunnelActive)
    }

    func testLegacyWifiPortSerialIsNotTreatedAsUSB() {
        mock = MockAdbClient()
        manager = USBDeviceManager(adbPath: "/fake/adb", client: mock)
        manager.startTracking()
        waitFor { self.mock.trackHandler != nil }

        let serial = "192.168.1.5:5555"
        mock.simulate(serial: serial, state: .device)
        waitFor { !self.mock.reverseRemoveCalls.isEmpty }

        XCTAssertFalse(manager.devices.contains { $0.serial == serial })
        XCTAssertTrue(mock.reverseCalls.isEmpty)
        XCTAssertFalse(manager.reverseTunnelActive)
    }

    func testUSBTransportClassification() {
        XCTAssertFalse(USBDeviceManager.isUSBTransport(serial: "adb-0008634A8000305-zO0yC3._adb-tls-connect._tcp"))
        XCTAssertFalse(USBDeviceManager.isUSBTransport(serial: "192.168.1.5:5555"))
        XCTAssertFalse(USBDeviceManager.isUSBTransport(serial: "emulator-5554"))
        XCTAssertTrue(USBDeviceManager.isUSBTransport(serial: "R58M12ABCDE"))
        XCTAssertTrue(USBDeviceManager.isUSBTransport(serial: "R58M12ABCDE", detailTokens: ["usb:1-1"]))
    }

    func testDevicesListingParsesSpaceSeparatedOutput() {
        let output = """
        List of devices attached
        adb-0008634A8000305-zO0yC3._adb-tls-connect._tcp device product:PacmanProIND model:A142P device:PacmanPro transport_id:33
        R58M12ABCDE           device usb:1-1 product:test model:test device:test transport_id:2

        """
        let parsed = DefaultAdbClient.parseDevicesListing(output)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].serial, "adb-0008634A8000305-zO0yC3._adb-tls-connect._tcp")
        XCTAssertEqual(parsed[0].state, "device")
        XCTAssertFalse(parsed[0].isUsb)
        XCTAssertEqual(parsed[0].model, "A142P")
        XCTAssertEqual(parsed[1].serial, "R58M12ABCDE")
        XCTAssertTrue(parsed[1].isUsb)
        XCTAssertEqual(parsed[1].model, "test")
    }

    func testUSBModelIsCollectedAndMatchedToPairedDeviceName() {
        mock = MockAdbClient()
        manager = USBDeviceManager(adbPath: "/fake/adb", client: mock)
        manager.startTracking()
        waitFor { self.mock.trackHandler != nil }

        mock.simulate(serial: "R58M12ABCDE", state: .device, model: "A142P")
        waitFor { self.manager.devices.contains { $0.serial == "R58M12ABCDE" && $0.model == "A142P" } }

        XCTAssertTrue(USBDeviceManager.isSameDevice(usbModel: "A142P", pairedName: "a142p"))
        XCTAssertTrue(USBDeviceManager.isSameDevice(usbModel: " A142P ", pairedName: "A142P"))
        XCTAssertFalse(USBDeviceManager.isSameDevice(usbModel: "A142P", pairedName: "Other"))
        XCTAssertFalse(USBDeviceManager.isSameDevice(usbModel: nil, pairedName: "A142P"))
        XCTAssertFalse(USBDeviceManager.isSameDevice(usbModel: "", pairedName: "A142P"))
    }

    func testTrackDevicesParserHandlesLengthPrefixedFrames() {
        let payload1 = "adb-0008634A8000305-zO0yC3._adb-tls-connect._tcp\tdevice\n"
        let payload2 = "R58M12ABCDE\tdevice\n"
        let frame1 = String(format: "%04x", payload1.utf8.count) + payload1
        let frame2 = String(format: "%04x", payload2.utf8.count) + payload2
        let bytes = Data((frame1 + frame2).utf8)

        // Feed in small chunks to exercise partial frames.
        var parser = TrackDevicesParser()
        var events: [(String, USBDeviceManager.AdbDeviceState)] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 5, bytes.count)
            events.append(contentsOf: parser.append(bytes.subdata(in: offset..<end)))
            offset = end
        }
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].0, "adb-0008634A8000305-zO0yC3._adb-tls-connect._tcp")
        XCTAssertEqual(events[0].1, .device)
        XCTAssertEqual(events[1].0, "R58M12ABCDE")
        XCTAssertEqual(events[1].1, .device)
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
    private var models: [String: String] = [:]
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

    func runDevices(adbPath: String) -> [(serial: String, state: String, isUsb: Bool, model: String?)] {
        trackDeviceEvents.compactMap { (serial, state) -> (serial: String, state: String, isUsb: Bool, model: String?)? in
            guard state == .device else { return nil }
            return (serial, "device", USBDeviceManager.isUSBTransport(serial: serial), models[serial])
        }
    }

    func simulate(serial: String, state: USBDeviceManager.AdbDeviceState, model: String? = nil) {
        if let model {
            models[serial] = model
        }
        trackDeviceEvents.append((serial, state))
        trackHandler?(serial, state)
    }
}
