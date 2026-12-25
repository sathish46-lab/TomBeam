import CryptoKit
import Foundation
import Network
import Security
import XCTest
@testable import Mirroring
import X509

/// Real-mTLS media socket tests for TcpMediaReceiver.
///
/// These tests exercise the actual listener/handshake/auth path:
///   * correct phone certificate + single-use token -> `MRM1 OK`
///   * plain TCP, no client cert, unpaired cert, wrong token -> refused
///   * token/session is single-use: after one authorized connection the listener closes
final class TcpMediaSecurityTest: XCTestCase {
    private let sessionId = "media-session-1"
    private let ssrc: UInt32 = 305419896
    private var receiver: TcpMediaReceiver?

    override func tearDown() {
        receiver?.stopAndWait()
        receiver = nil
        super.tearDown()
    }

    private func makeOffer() -> SessionOffer {
        SessionOffer(
            version: SignalingParser.version,
            deviceId: "phone-device-1",
            sessionId: sessionId,
            direction: "android_to_mac",
            transport: "wifi",
            mediaPort: 0,
            video: VideoParams(
                codec: "h264", profile: "constrained_baseline", level: 40,
                width: 960, height: 540, fps: 30, bitrateBps: 6_000_000,
                keyframeIntervalMs: 1000
            ),
            audio: AudioParams(codec: "aac_lc", sampleRate: 48000, channels: 1, bitrateBps: 128_000),
            security: SessionSecurity(ssrc: ssrc)
        )
    }

    private func startReceiver(answer: @escaping (SessionAnswer) -> Void,
                               failed: @escaping (String, String) -> Void) throws -> UInt16 {
        let identity = try XCTUnwrap(CertificateStore.secIdentity)
        let portSemaphore = DispatchSemaphore(value: 0)
        var port: UInt16 = 0
        receiver = TcpMediaReceiver(expectedPeerFingerprint: CertificateStore.fingerprintHex,
                                    identity: identity,
                                    connectTimeout: 2)
        receiver?.onAnswer = { ans in
            answer(ans)
            portSemaphore.signal()
        }
        receiver?.onConnectionFailed = { code, message in
            failed(code, message)
            portSemaphore.signal()
        }
        receiver?.start(offer: makeOffer())
        guard portSemaphore.wait(timeout: .now() + 3) == .success else {
            throw NSError(domain: "TcpMediaSecurityTest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "media receiver did not answer"])
        }
        guard let ans = lastAnswer else { throw NSError(domain: "TcpMediaSecurityTest", code: 2) }
        port = UInt16(ans.mediaPort)
        return port
    }

    private var lastAnswer: SessionAnswer?

    private func connectClient(port: UInt16, identity: SecIdentity?,
                               tls: Bool = true, timeout: TimeInterval = 3) -> MediaTestClient {
        let client = MediaTestClient(host: "127.0.0.1", port: port, useTLS: tls, identity: identity)
        _ = client.connect(timeout: timeout)
        return client
    }

    func testCorrectCertificateAndTokenAreAccepted() throws {
        let port = try startReceiver(answer: { self.lastAnswer = $0 }, failed: { _, _ in })
        let token = try XCTUnwrap(lastAnswer?.security.token)
        let client = connectClient(port: port, identity: try XCTUnwrap(CertificateStore.secIdentity))
        defer { client.close() }
        let ack = try XCTUnwrap(client.sendAuthAndReadAck(sessionId: sessionId, token: token))
        XCTAssertEqual(ack, "MRM1 OK")
    }

    func testPlainTcpIsRefused() throws {
        let port = try startReceiver(answer: { self.lastAnswer = $0 }, failed: { _, _ in })
        let token = try XCTUnwrap(lastAnswer?.security.token)
        let client = connectClient(port: port, identity: nil, tls: false)
        defer { client.close() }
        let ready = client.waitForReady(timeout: 2)
        XCTAssertFalse(ready, "Plain TCP must not complete the media handshake")
        _ = try? client.sendAuthAndReadAck(sessionId: sessionId, token: token, timeout: 1)
    }

    func testNoClientCertificateIsRefused() throws {
        let port = try startReceiver(answer: { self.lastAnswer = $0 }, failed: { _, _ in })
        let token = try XCTUnwrap(lastAnswer?.security.token)
        let client = connectClient(port: port, identity: nil, tls: true)
        defer { client.close() }
        XCTAssertFalse(client.waitForReady(timeout: 3), "TLS without a client certificate must fail")
    }

    func testUnpairedCertificateIsRefused() throws {
        let port = try startReceiver(answer: { self.lastAnswer = $0 }, failed: { _, _ in })
        let token = try XCTUnwrap(lastAnswer?.security.token)
        let identity = try makeUnpairedIdentity()
        XCTAssertNotEqual(CertificateStore.fingerprintHex, certificateFingerprint(identity))
        let client = connectClient(port: port, identity: identity, tls: true)
        defer { client.close() }
        XCTAssertFalse(client.waitForReady(timeout: 3), "Unpaired client certificate must fail TLS verification")
    }

    func testWrongTokenIsRejected() throws {
        let port = try startReceiver(answer: { self.lastAnswer = $0 }, failed: { _, _ in })
        let client = connectClient(port: port, identity: try XCTUnwrap(CertificateStore.secIdentity))
        defer { client.close() }
        XCTAssertTrue(client.waitForReady(timeout: 3))
        let ack = client.sendAuthAndReadAck(sessionId: sessionId, token: "wrong-wrong-wrong-wrong-wrong-wrong-wrong-wrong", timeout: 2)
        XCTAssertNil(ack, "Wrong media token must not receive MRM1 OK")
    }

    func testTokenIsSingleUse() throws {
        let port = try startReceiver(answer: { self.lastAnswer = $0 }, failed: { _, _ in })
        let token = try XCTUnwrap(lastAnswer?.security.token)
        let first = connectClient(port: port, identity: try XCTUnwrap(CertificateStore.secIdentity))
        defer { first.close() }
        XCTAssertTrue(first.waitForReady(timeout: 3))
        XCTAssertEqual(try XCTUnwrap(first.sendAuthAndReadAck(sessionId: sessionId, token: token)), "MRM1 OK")

        let second = connectClient(port: port, identity: try XCTUnwrap(CertificateStore.secIdentity))
        defer { second.close() }
        XCTAssertFalse(second.waitForReady(timeout: 2), "The listener must be closed after one authorized session")
    }

    private func certificateFingerprint(_ identity: SecIdentity) -> String? {
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess,
              let cert else { return nil }
        let der = SecCertificateCopyData(cert) as Data
        return CertificateStore.sha256Hex(der)
    }

    private func makeUnpairedIdentity() throws -> SecIdentity {
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName { CommonName("Unpaired Phone") }
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(key.publicKey),
            notValidBefore: Date().addingTimeInterval(-86_400),
            notValidAfter: Date().addingTimeInterval(3650 * 86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
            },
            issuerPrivateKey: .init(key)
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        let der = Data(serializer.serializedBytes)
        guard let secCert = SecCertificateCreateWithData(nil, der as CFData) else {
            throw NSError(domain: "TcpMediaSecurityTest", code: 3)
        }
        let keyData = key.x963Representation
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        guard let secKey = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, nil),
              let identity = SecIdentityCreate(nil, secCert, secKey) else {
            throw NSError(domain: "TcpMediaSecurityTest", code: 4)
        }
        return identity
    }
}

/// Minimal raw media client for tests. Mirrors the Android wire format enough to
/// drive TcpMediaReceiver's auth handshake.
final class MediaTestClient {
    private let queue = DispatchQueue(label: "mirroring.test.media-client")
    private let connection: NWConnection
    private var buffer = [UInt8]()

    private(set) var ready = false
    private(set) var failed = false
    private(set) var cancelled = false

    init(host: String, port: UInt16, useTLS: Bool, identity: SecIdentity?) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters: NWParameters
        if useTLS {
            let tls = NWProtocolTLS.Options()
            let sec = tls.securityProtocolOptions
            sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
            if let identity, let local = sec_identity_create(identity) {
                sec_protocol_options_set_local_identity(sec, local)
            }
            parameters = NWParameters(tls: tls, tcp: tcp)
        } else {
            parameters = NWParameters(tls: nil, tcp: tcp)
        }
        connection = NWConnection(host: .ipv4(IPv4Address(host)!),
                                  port: .init(rawValue: port), using: parameters)
    }

    func connect(timeout: TimeInterval = 3) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.ready = true
                semaphore.signal()
            case .failed:
                self.failed = true
                semaphore.signal()
            case .cancelled:
                self.cancelled = true
                semaphore.signal()
            default:
                break
            }
        }
        connection.start(queue: queue)
        return semaphore.wait(timeout: .now() + timeout) == .success
    }

    func waitForReady(timeout: TimeInterval = 3) -> Bool {
        if ready { return true }
        let semaphore = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if state == .ready { self.ready = true; semaphore.signal() }
            else if state == .failed { self.failed = true; semaphore.signal() }
            else if state == .cancelled { self.cancelled = true; semaphore.signal() }
        }
        return semaphore.wait(timeout: .now() + timeout) == .success && ready
    }

    func sendAuthAndReadAck(sessionId: String, token: String, timeout: TimeInterval = 3) -> String? {
        guard waitForReady(timeout: timeout) else { return nil }
        let line = "MRM1 \(sessionId) \(token)\n"
        let semaphore = DispatchSemaphore(value: 0)
        connection.send(content: Data(line.utf8), contentContext: .defaultMessage, isComplete: true,
                        completion: .contentProcessed { _ in semaphore.signal() })
        guard semaphore.wait(timeout: .now() + timeout) == .success else { return nil }
        return receiveLine(timeout: timeout)
    }

    private func receiveLine(timeout: TimeInterval = 3) -> String? {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: String? = nil

        func attempt() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    self.buffer.append(contentsOf: data)
                }
                if let nl = self.buffer.firstIndex(of: 0x0A) {
                    outcome = String(bytes: self.buffer[..<nl], encoding: .utf8)
                    self.buffer.removeFirst(nl + 1)
                    semaphore.signal()
                    return
                }
                if error != nil || isComplete {
                    semaphore.signal()
                    return
                }
                attempt()
            }
        }

        attempt()
        guard semaphore.wait(timeout: .now() + timeout) == .success else { return nil }
        return outcome
    }

    func close() {
        connection.cancel()
    }
}
