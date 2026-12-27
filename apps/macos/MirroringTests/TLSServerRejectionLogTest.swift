import XCTest
import Security
@testable import Mirroring

final class TLSServerRejectionLogTest: XCTestCase {
    private var server: TLSServer?
    private var delegate: RejectionTestServerDelegate?

    override func tearDown() {
        server?.stop()
        server = nil
        delegate = nil
        super.tearDown()
    }

    func testRejectionLineShowsOnlyFingerprintPrefixAndSanitizesDetail() {
        let fingerprint = "abcdef0123456789" + String(repeating: "ab", count: 24)
        let line = TLSServerRejectionLog.line(
            reason: .unpaired,
            fingerprint: fingerprint,
            detail: "first line\nsecond line token=secret"
        )
        XCTAssertTrue(line.hasPrefix("TLSServer: rejection reason=unpaired fingerprint=abcdef01"))
        XCTAssertFalse(line.contains(fingerprint))
        XCTAssertFalse(line.contains("\n"))
        XCTAssertFalse(line.contains("token=secret"))
        XCTAssertEqual(TLSServerRejectionLog.fingerprintPrefix(nil), "none")
    }

    func testMalformedOfferLogsRejectionAndSendsProtocolError() throws {
        let logs = LogCollector()
        let (server, port) = try startServer(pairingActive: true, logs: logs)
        let client = LoopbackWebSocketClient(port: port, clientIdentity: try XCTUnwrap(CertificateStore.secIdentity))
        defer { client.stop() }
        try client.connect()

        try client.sendJSON(offerJSON(fps: 145))
        let responseText = try client.receiveText()
        let response = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(responseText.utf8)) as? [String: Any]
        )
        XCTAssertEqual(response["type"] as? String, "connection_failed")
        XCTAssertEqual(response["session_id"] as? String, "session-1234")
        XCTAssertEqual(response["code"] as? String, "protocol_error")

        waitUntil(timeout: 3) {
            logs.snapshot.contains { $0.contains("reason=parse_failed") }
        }
        let line = try XCTUnwrap(logs.snapshot.first { $0.contains("reason=parse_failed") })
        XCTAssertTrue(line.contains("fingerprint=\(TLSServerRejectionLog.fingerprintPrefix(CertificateStore.fingerprintHex))"))
        XCTAssertFalse(line.contains(CertificateStore.fingerprintHex))
        XCTAssertFalse(line.contains(String(repeating: "00", count: 32)))
    }

    func testUnpairedSessionLogsRejectionAndSendsUnpairedDevice() throws {
        let logs = LogCollector()
        let (server, port) = try startServer(pairingActive: true, logs: logs)
        let client = LoopbackWebSocketClient(port: port, clientIdentity: try XCTUnwrap(CertificateStore.secIdentity))
        defer { client.stop() }
        try client.connect()

        try client.sendJSON(offerJSON(fps: 30))
        let responseText = try client.receiveText()
        let response = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(responseText.utf8)) as? [String: Any]
        )
        XCTAssertEqual(response["type"] as? String, "connection_failed")
        XCTAssertEqual(response["code"] as? String, "unpaired_device")
        XCTAssertEqual(response["message"] as? String, "Mac does not recognise this phone. Pair again.")

        waitUntil(timeout: 3) {
            logs.snapshot.contains { $0.contains("reason=unpaired_session") }
        }
        let line = try XCTUnwrap(logs.snapshot.first { $0.contains("reason=unpaired_session") })
        XCTAssertTrue(line.contains("fingerprint=\(TLSServerRejectionLog.fingerprintPrefix(CertificateStore.fingerprintHex))"))
        XCTAssertFalse(line.contains(CertificateStore.fingerprintHex))
    }

    func testTlsRejectedUnpairedClientLogsPublicLine() throws {
        let logs = LogCollector()
        let (_, port) = try startServer(pairingActive: false, logs: logs)
        let client = LoopbackWebSocketClient(port: port, clientIdentity: try XCTUnwrap(CertificateStore.secIdentity))
        defer { client.stop() }
        try? client.connect()

        waitUntil(timeout: 3) {
            logs.snapshot.contains { $0.contains("reason=unpaired ") }
        }
        let line = try XCTUnwrap(logs.snapshot.first { $0.contains("reason=unpaired ") })
        XCTAssertTrue(line.contains("fingerprint=\(TLSServerRejectionLog.fingerprintPrefix(CertificateStore.fingerprintHex))"))
        XCTAssertFalse(line.contains(CertificateStore.fingerprintHex))
    }

    private func startServer(pairingActive: Bool, logs: LogCollector) throws -> (TLSServer, UInt16) {
        let identity = try XCTUnwrap(CertificateStore.secIdentity)
        let server = TLSServer()
        let delegate = RejectionTestServerDelegate()
        self.delegate = delegate
        server.delegate = delegate
        server.rejectionLogSink = { logs.append($0) }
        if pairingActive {
            server.pairingCodeBecameActive()
        }
        try server.start(on: 0, identity: identity, macDeviceId: CertificateStore.deviceId)
        self.server = server
        return (server, try waitForPort(server))
    }

    private func offerJSON(fps: Int) -> [String: Any] {
        [
            "type": "session_offer",
            "version": 3,
            "device_id": "phone-device-1",
            "session_id": "session-1234",
            "direction": "android_to_mac",
            "transport": "wifi",
            "media_port": 19001,
            "video": [
                "codec": "h264",
                "profile": "constrained_baseline",
                "level": 40,
                "width": 862,
                "height": 1920,
                "fps": fps,
                "bitrate_bps": 6_000_000,
                "keyframe_interval_ms": 1000,
            ],
            "audio": [
                "codec": "aac_lc",
                "sample_rate": 48000,
                "channels": 1,
                "bitrate_bps": 128_000,
            ],
            "security": [
                "ssrc": 305419896,
            ],
        ]
    }

    private func waitForPort(_ server: TLSServer, timeout: TimeInterval = 3) throws -> UInt16 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if server.port > 0 { return server.port }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("Server did not bind a port in time")
        throw NSError(domain: "TLSServerRejectionLogTest", code: 1)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline && !condition() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
}

private final class RejectionTestServerDelegate: TLSServer.Delegate {
    func server(_ server: TLSServer,
                didReceivePairRequest payload: TLSServer.PairRequestPayload,
                complete: @escaping (Bool, String?) -> Void) {
        complete(false, "test")
    }

    func server(_ server: TLSServer,
                didReceiveSessionMessage text: String,
                from deviceId: String,
                remoteHost: String?) {
    }
}

private final class LogCollector {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}
