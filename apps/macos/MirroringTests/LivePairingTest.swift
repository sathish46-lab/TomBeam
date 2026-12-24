import XCTest
@testable import Mirroring

/// Opt-in live test: starts the real Mac services on port 18080, shows a fresh
/// manual check code, and waits for a USB-attached Android phone to enter it.
///
/// Run with:
///   MIRRORING_TEST_NO_SERVER=1 MIRRORING_LIVE_PAIRING=1 \
///   MIRRORING_LIVE_CODE_FILE=/tmp/mirroring-check-code.txt \
///   xcodebuild ... -only-testing:MirroringTests/LivePairingTest test
final class LivePairingTest: XCTestCase {
    private static let flagPath = "/tmp/mirroring-live-pairing.enabled"
    private static let defaultCodePath = "/tmp/mirroring-check-code.txt"

    func testAndroidPhonePairsWithManualCheckCode() throws {
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: Self.flagPath),
            "Create \(Self.flagPath) with an Android phone on adb reverse to run"
        )

        let services = AppServices(port: TLSServer.defaultPort, enableUSBDiscovery: false)
        defer { services.stop() }

        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline && !services.serverReady && services.serverError == nil {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(services.serverReady, "Server did not become ready: \(services.serverError ?? "unknown")")
        XCTAssertEqual(Int(services.boundPort), TLSServer.defaultPort)

        let pairing = services.pairingViewModel
        pairing.generateCode()
        let active = try XCTUnwrap(pairing.activeCode, "Pairing code was not generated")
        let payloadData = try XCTUnwrap(active.payload.data(using: .utf8))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: payloadData) as? [String: Any])
        let token = try XCTUnwrap(fields["token"] as? String)
        let fingerprint = try XCTUnwrap(fields["fingerprint_sha256"] as? String)
        let checkCode = CheckCode.make(token: token, fingerprint: fingerprint)
        let digits = checkCode.filter { $0.isNumber }

        let codePath = ProcessInfo.processInfo.environment["MIRRORING_LIVE_CODE_FILE"] ?? Self.defaultCodePath
        try digits.write(toFile: codePath, atomically: true, encoding: .utf8)
        print("LIVE_PAIRING_CHECK_CODE=\(checkCode)")

        let waitDeadline = Date().addingTimeInterval(70)
        while Date() < waitDeadline {
            if case .connected = pairing.uiState { break }
            if case .error = pairing.uiState { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        if case .connected = pairing.uiState {
            XCTAssertFalse(pairing.pairedDevices.isEmpty, "Paired devices list did not refresh")
            print("LIVE_PAIRING_SUCCESS devices=\(pairing.pairedDevices.map(\.name))")
        } else {
            XCTFail("Did not pair; state=\(pairing.uiState)")
        }
    }
}
