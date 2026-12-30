import XCTest
@testable import Mirroring

final class MenuBarStatusModelTests: XCTestCase {

    private let pairedPhone = DeviceSummary(id: "phone-1", name: "Pixel 8", status: .connected)

    private func usbDevice(model: String? = "Pixel 8", state: USBDeviceManager.AdbDeviceState = .device) -> USBDeviceManager.USBDevice {
        USBDeviceManager.USBDevice(
            id: "serial-1",
            serial: "serial-1",
            state: state,
            reverseTunnelActive: true,
            model: model
        )
    }

    func testIdleNoPairedDevices() {
        let model = MenuBarStatusModel.status(
            receiverState: .idle,
            pairedDevices: [],
            wifiDeviceIds: [],
            usbDevices: [],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "No paired devices")
        XCTAssertNil(model.subtitle)
        XCTAssertNil(model.statsLine)
        XCTAssertNil(model.clipboardLine)
        XCTAssertFalse(model.canShowVideoWindow)
        XCTAssertFalse(model.canStop)
        XCTAssertEqual(model.iconName, "rectangle.on.rectangle")
    }

    func testIdlePairedOffline() {
        let model = MenuBarStatusModel.status(
            receiverState: .idle,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: [],
            usbDevices: [],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Pixel 8 — Paired · Offline")
        XCTAssertFalse(model.canStop)
        XCTAssertFalse(model.canShowVideoWindow)
    }

    func testIdleConnectedWifi() {
        let model = MenuBarStatusModel.status(
            receiverState: .idle,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: ["phone-1"],
            usbDevices: [],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Pixel 8 — Connected")
        XCTAssertEqual(model.subtitle, "Wi-Fi")
        XCTAssertFalse(model.canStop)
    }

    func testIdleConnectedUsb() {
        let model = MenuBarStatusModel.status(
            receiverState: .idle,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: [],
            usbDevices: [usbDevice()],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Pixel 8 — Connected")
        XCTAssertEqual(model.subtitle, "USB")
    }

    func testIdleConnectedBoth() {
        let model = MenuBarStatusModel.status(
            receiverState: .idle,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: ["phone-1"],
            usbDevices: [usbDevice()],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Pixel 8 — Connected")
        XCTAssertEqual(model.subtitle, "Wi-Fi / USB")
    }

    func testConnecting() {
        let model = MenuBarStatusModel.status(
            receiverState: .connecting,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: ["phone-1"],
            usbDevices: [],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Connecting to Pixel 8…")
        XCTAssertTrue(model.canStop)
        XCTAssertTrue(model.canShowVideoWindow)
        XCTAssertEqual(model.iconName, "play.rectangle.fill")
    }

    func testReceivingWithStats() {
        let stats = DebugStats(fps: 30, bitrateMbps: 6.0, rttMs: 12, framesPerSecond: 30)
        let model = MenuBarStatusModel.status(
            receiverState: .receiving,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: ["phone-1"],
            usbDevices: [],
            stats: stats,
            videoSize: CGSize(width: 1920, height: 1080),
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Receiving from Pixel 8 · Wi-Fi")
        XCTAssertEqual(model.statsLine, "1920×1080 · 30 fps · 6.0 Mbps · 12 ms")
        XCTAssertTrue(model.canStop)
        XCTAssertTrue(model.canShowVideoWindow)
    }

    func testReceivingZeroStatsOmitsStatsLine() {
        let stats = DebugStats(fps: 0, bitrateMbps: 0, rttMs: 0, framesPerSecond: 0)
        let model = MenuBarStatusModel.status(
            receiverState: .receiving,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: [],
            usbDevices: [],
            stats: stats,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Receiving from Pixel 8")
        XCTAssertNil(model.statsLine)
    }

    func testLost() {
        let model = MenuBarStatusModel.status(
            receiverState: .lost,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: ["phone-1"],
            usbDevices: [],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: false,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.title, "Connection lost with Pixel 8")
        XCTAssertFalse(model.canStop)
        XCTAssertTrue(model.canShowVideoWindow)
    }

    func testClipboardSummaryWhenEnabled() {
        let model = MenuBarStatusModel.status(
            receiverState: .idle,
            pairedDevices: [pairedPhone],
            wifiDeviceIds: ["phone-1"],
            usbDevices: [],
            stats: nil,
            videoSize: .zero,
            clipboardSendEnabled: true,
            clipboardReceiveEnabled: false
        )

        XCTAssertEqual(model.clipboardLine, "Clipboard: Send on · Receive off")
    }
}
