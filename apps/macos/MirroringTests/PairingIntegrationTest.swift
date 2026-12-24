import XCTest
import Network
import Security
@testable import Mirroring

/// End-to-end loopback pairing test using the same PairingViewModel, TLSServer
/// and PairingStore wiring the app uses. The client is a real mTLS WebSocket
/// connection carrying the Mac's test certificate.
final class PairingIntegrationTest: XCTestCase {

    func testManualCheckCodePairingIsRejected() throws {
        // Manual check-code pairing is disabled: QR only with certificate pinning.
        let identity = try XCTUnwrap(CertificateStore.secIdentity)
        let persistence = InMemoryPairingPersistence()
        let store = PairingStore(persistence: persistence)
        let viewModel = PairingViewModel(
            macName: "Test Mac",
            store: store,
            macIdentity: .current
        )
        let server = TLSServer()
        server.delegate = viewModel
        viewModel.link(tlsServer: server)
        try server.start(on: 0, identity: identity, macDeviceId: CertificateStore.deviceId)
        defer { server.stop() }

        let port = try waitForPort(server)
        viewModel.generateCode()
        let active = try XCTUnwrap(viewModel.activeCode)
        let payloadData = try XCTUnwrap(active.payload.data(using: .utf8))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: payloadData) as? [String: Any])
        let token = try XCTUnwrap(fields["token"] as? String)
        let fingerprint = try XCTUnwrap(fields["fingerprint_sha256"] as? String)
        let checkCode = CheckCode.make(token: token, fingerprint: fingerprint).filter { $0.isNumber }
        XCTAssertEqual(checkCode.count, 9)

        let client = LoopbackWebSocketClient(port: port, clientIdentity: identity)
        defer { client.stop() }
        try client.connect()

        try client.sendJSON([
            "type": "pair_request",
            "version": 2,
            "device_id": CertificateStore.deviceId,
            "device_name": "Test Phone",
            "platform": "android",
            "token": checkCode,
            "device_cert_fingerprint": CertificateStore.fingerprintHex,
        ])
        let responseText = try client.receiveText()
        let responseData = Data(responseText.utf8)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        XCTAssertEqual(response["type"] as? String, "pair_result")
        XCTAssertEqual(response["device_id"] as? String, CertificateStore.deviceId)
        XCTAssertEqual(response["success"] as? Bool, false)
        XCTAssertEqual(response["reason"] as? String, "invalid_token")

        XCTAssertTrue(viewModel.pairedDevices.isEmpty)
        XCTAssertFalse(store.isPaired(deviceId: CertificateStore.deviceId,
                                      fingerprint: CertificateStore.fingerprintHex))
    }

    func testQrTokenPairingSucceeds() throws {
        // QR pairing with certificate pinning still works.
        let identity = try XCTUnwrap(CertificateStore.secIdentity)
        let persistence = InMemoryPairingPersistence()
        let store = PairingStore(persistence: persistence)
        let viewModel = PairingViewModel(
            macName: "Test Mac",
            store: store,
            macIdentity: .current
        )
        let server = TLSServer()
        server.delegate = viewModel
        viewModel.link(tlsServer: server)
        try server.start(on: 0, identity: identity, macDeviceId: CertificateStore.deviceId)
        defer { server.stop() }

        let port = try waitForPort(server)
        viewModel.generateCode()
        let active = try XCTUnwrap(viewModel.activeCode)
        let payloadData = try XCTUnwrap(active.payload.data(using: .utf8))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: payloadData) as? [String: Any])
        let token = try XCTUnwrap(fields["token"] as? String)
        let fingerprint = try XCTUnwrap(fields["fingerprint_sha256"] as? String)
        XCTAssertEqual(fingerprint, CertificateStore.fingerprintHex)

        let client = LoopbackWebSocketClient(port: port, clientIdentity: identity)
        defer { client.stop() }
        try client.connect()

        try client.sendJSON([
            "type": "pair_request",
            "version": 2,
            "device_id": CertificateStore.deviceId,
            "device_name": "Test Phone",
            "platform": "android",
            "token": token,
            "device_cert_fingerprint": CertificateStore.fingerprintHex,
        ])
        let responseText = try client.receiveText()
        let responseData = Data(responseText.utf8)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        XCTAssertEqual(response["type"] as? String, "pair_result")
        XCTAssertEqual(response["device_id"] as? String, CertificateStore.deviceId)
        XCTAssertEqual(response["success"] as? Bool, true)

        waitUntil(timeout: 3) { !viewModel.pairedDevices.isEmpty }
        XCTAssertEqual(viewModel.pairedDevices.map(\.id), [CertificateStore.deviceId])
        XCTAssertTrue(store.isPaired(deviceId: CertificateStore.deviceId,
                                     fingerprint: CertificateStore.fingerprintHex))
        let reloaded = PairingStore(persistence: persistence)
        XCTAssertTrue(reloaded.isPaired(deviceId: CertificateStore.deviceId,
                                        fingerprint: CertificateStore.fingerprintHex))
        if case .connected = viewModel.uiState {
            // expected
        } else {
            XCTFail("Expected connected UI state, got \(viewModel.uiState)")
        }
        XCTAssertNil(viewModel.activeCode)
    }

    func testIdentityMustMatchCertificatePrefix() {
        let fingerprint = "ab" + String(repeating: "c", count: 62)
        let deviceId = String(fingerprint.prefix(32))
        XCTAssertTrue(PairingViewModel.isValidDeviceIdentity(deviceId: deviceId, fingerprint: fingerprint))
        XCTAssertFalse(PairingViewModel.isValidDeviceIdentity(deviceId: "other-device-id-123456789012345", fingerprint: fingerprint))
        XCTAssertFalse(PairingViewModel.isValidDeviceIdentity(deviceId: deviceId, fingerprint: "zz"))
        XCTAssertTrue(PairingViewModel.isValidDeviceIdentity(deviceId: deviceId, fingerprint: fingerprint.uppercased()))
    }

    private func waitForPort(_ server: TLSServer, timeout: TimeInterval = 3) throws -> UInt16 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if server.port > 0 { return server.port }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("Server did not bind a port in time")
        throw NSError(domain: "PairingIntegrationTest", code: 1)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline && !condition() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
}

private enum LoopbackError: Error {
    case connect(String)
    case send(String)
    case receive(String)
    case handshake(String)
    case timeout
}

/// Minimal mTLS WebSocket client mirroring the Android client's wire format.
private final class LoopbackWebSocketClient {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mirroring.tests.loopback-client")
    private var buffer = Data()

    init(port: UInt16, clientIdentity: SecIdentity) {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        if let local = sec_identity_create(clientIdentity) {
            sec_protocol_options_set_local_identity(sec, local)
        }
        sec_protocol_options_set_peer_authentication_required(sec, true)
        sec_protocol_options_set_verify_block(sec, { _, _, complete in
            complete(true)
        }, queue)

        let parameters = NWParameters(tls: tls)
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: 1)!
        let host = NWEndpoint.Host.ipv4(IPv4Address("127.0.0.1")!)
        connection = NWConnection(host: host, port: endpointPort, using: parameters)
    }

    func connect(timeout: TimeInterval = 5) throws {
        let semaphore = DispatchSemaphore(value: 0)
        var failure: String?
        var finished = false
        connection.stateUpdateHandler = { state in
            guard !finished else { return }
            switch state {
            case .ready:
                finished = true
                semaphore.signal()
            case .failed(let error):
                finished = true
                failure = String(describing: error)
                semaphore.signal()
            default:
                break
            }
        }
        connection.start(queue: queue)
        guard Self.wait(semaphore, timeout: timeout) else {
            throw LoopbackError.timeout
        }
        if let failure {
            throw LoopbackError.connect(failure)
        }
        try performWebSocketHandshake()
    }

    private func performWebSocketHandshake() throws {
        var keyBytes = [UInt8](repeating: 0, count: 16)
        for i in keyBytes.indices { keyBytes[i] = UInt8.random(in: 0...255) }
        let key = Data(keyBytes).base64EncodedString()
        let request = "GET / HTTP/1.1\r\n" +
            "Host: 127.0.0.1\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Key: \(key)\r\n" +
            "Sec-WebSocket-Version: 13\r\n" +
            "\r\n"
        try sendRaw(Data(request.utf8))
        while headerEnd() == nil {
            buffer.append(try receiveChunk())
        }
        let end = headerEnd()!
        let headerData = buffer.prefix(end)
        let header = String(data: Data(headerData), encoding: .utf8) ?? ""
        buffer.removeFirst(end)
        guard header.contains(" 101 ") else {
            throw LoopbackError.handshake(header)
        }
    }

    private func headerEnd() -> Int? {
        let marker = Data("\r\n\r\n".utf8)
        guard let range = buffer.range(of: marker) else { return nil }
        return range.upperBound
    }

    func sendJSON(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try sendText(data)
    }

    private func sendText(_ payload: Data) throws {
        var maskKey = [UInt8](repeating: 0, count: 4)
        for i in maskKey.indices { maskKey[i] = UInt8.random(in: 0...255) }
        var masked = [UInt8](repeating: 0, count: payload.count)
        let bytes = [UInt8](payload)
        for i in bytes.indices {
            masked[i] = bytes[i] ^ maskKey[i % 4]
        }
        var frame = Data()
        frame.append(0x81)
        let length = masked.count
        if length < 126 {
            frame.append(UInt8(0x80 | length))
        } else if length <= 0xFFFF {
            frame.append(UInt8(0x80 | 126))
            frame.append(UInt8((length >> 8) & 0xFF))
            frame.append(UInt8(length & 0xFF))
        } else {
            frame.append(UInt8(0x80 | 127))
            var value = UInt64(length)
            for _ in 0..<8 {
                frame.append(UInt8(value & 0xFF))
                value >>= 8
            }
        }
        frame.append(contentsOf: maskKey)
        frame.append(contentsOf: masked)
        try sendRaw(frame)
    }

    func receiveText(timeout: TimeInterval = 5) throws -> String {
        var header = try readExact(2)
        let opcode = header[0] & 0x0F
        var length = Int(header[1] & 0x7F)
        if length == 126 {
            let ext = try readExact(2)
            length = (Int(ext[0]) << 8) | Int(ext[1])
        } else if length == 127 {
            let ext = try readExact(8)
            var value: UInt64 = 0
            for byte in ext { value = (value << 8) | UInt64(byte) }
            length = Int(value)
        }
        if opcode == 0x9 {
            // Ping: reply with pong.
            try sendPong(payload: try readExact(length))
            return try receiveText(timeout: timeout)
        }
        guard opcode == 0x1 else {
            throw LoopbackError.receive("unexpected opcode \(opcode)")
        }
        let payload = try readExact(length)
        guard let text = String(data: payload, encoding: .utf8) else {
            throw LoopbackError.receive("invalid utf8")
        }
        return text
    }

    private func sendPong(payload: Data) throws {
        var maskKey = [UInt8](repeating: 0, count: 4)
        for i in maskKey.indices { maskKey[i] = UInt8.random(in: 0...255) }
        let bytes = [UInt8](payload)
        var frame = Data([0x8A, UInt8(0x80 | bytes.count)])
        frame.append(contentsOf: maskKey)
        for (i, byte) in bytes.enumerated() { frame.append(byte ^ maskKey[i % 4]) }
        try sendRaw(frame)
    }

    private func sendRaw(_ data: Data) throws {
        let semaphore = DispatchSemaphore(value: 0)
        var failure: String?
        connection.send(content: data, contentContext: .defaultMessage, isComplete: true,
                        completion: .contentProcessed { error in
            if let error { failure = String(describing: error) }
            semaphore.signal()
        })
        guard Self.wait(semaphore, timeout: 5) else {
            throw LoopbackError.timeout
        }
        if let failure {
            throw LoopbackError.send(failure)
        }
    }

    private func receiveChunk() throws -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<Data, LoopbackError>?
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            if let error {
                outcome = .failure(.receive(String(describing: error)))
            } else if let data, !data.isEmpty {
                outcome = .success(data)
            } else if isComplete {
                outcome = .failure(.receive("closed"))
            } else {
                outcome = .success(Data())
            }
            semaphore.signal()
        }
        guard Self.wait(semaphore, timeout: 5) else {
            throw LoopbackError.timeout
        }
        guard let outcome else { throw LoopbackError.receive("no outcome") }
        return try outcome.get()
    }

    private func readExact(_ count: Int) throws -> Data {
        while buffer.count < count {
            buffer.append(try receiveChunk())
        }
        let result = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(result)
    }

    func stop() {
        connection.cancel()
    }

    /// Pump the main run loop while waiting so main-queue callbacks in the app
    /// code under test (PairingViewModel/TLSServer) can run on this thread.
    private static func wait(_ semaphore: DispatchSemaphore, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if semaphore.wait(timeout: .now()) == .success { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return false
    }
}
