import XCTest
@testable import Mirroring

final class SignalingParserTest: XCTestCase {
    func testValidPairRequest() throws {
        let json = """
        {"type":"pair_request","version":1,"device_id":"phone-1","device_name":"My Phone","platform":"android","token":"abc123","device_cert_fingerprint":"deadbeef"}
        """
        let message = try SignalingParser.parse(json)
        switch message {
        case .pairRequest(let req):
            XCTAssertEqual(req.deviceId, "phone-1")
            XCTAssertEqual(req.token, "abc123")
            XCTAssertEqual(req.deviceCertFingerprint, "deadbeef")
        case .pairResult, .sessionOffer, .sessionAnswer, .iceCandidate, .sessionStarted, .sessionStopped, .connectionFailed:
            XCTFail("Expected pair_request")
        }
    }

    func testValidPairResultSuccess() throws {
        let json = """
        {"type":"pair_result","version":1,"device_id":"phone-1","success":true,"mac_name":"My Mac"}
        """
        let message = try SignalingParser.parse(json)
        switch message {
        case .pairResult(let res):
            XCTAssertTrue(res.success)
            XCTAssertEqual(res.macName, "My Mac")
            XCTAssertNil(res.reason)
        case .pairRequest, .sessionOffer, .sessionAnswer, .iceCandidate, .sessionStarted, .sessionStopped, .connectionFailed:
            XCTFail("Expected pair_result")
        }
    }

    func testValidPairResultFailure() throws {
        let json = """
        {"type":"pair_result","version":1,"device_id":"phone-1","success":false,"reason":"invalid_token"}
        """
        let message = try SignalingParser.parse(json)
        switch message {
        case .pairResult(let res):
            XCTAssertFalse(res.success)
            XCTAssertEqual(res.reason, "invalid_token")
            XCTAssertNil(res.macName)
        case .pairRequest, .sessionOffer, .sessionAnswer, .iceCandidate, .sessionStarted, .sessionStopped, .connectionFailed:
            XCTFail("Expected pair_result")
        }
    }

    func testMissingDeviceId() {
        let json = """
        {"type":"pair_request","version":1,"device_name":"My Phone","platform":"android","token":"abc","device_cert_fingerprint":"deadbeef"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { error in
            XCTAssertEqual(error as? SignalingError, .missingDeviceId)
        }
    }

    func testWrongVersion() {
        let json = """
        {"type":"pair_request","version":2,"device_id":"phone-1","device_name":"My Phone","platform":"android","token":"abc","device_cert_fingerprint":"deadbeef"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { error in
            XCTAssertEqual(error as? SignalingError, .wrongVersion)
        }
    }

    func testUnknownType() {
        let json = """
        {"type":"bogus_message","version":1,"device_id":"phone-1","session_id":"s1","direction":"android_to_mac","sdp":"v=0"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { error in
            XCTAssertEqual(error as? SignalingError, .unknownType)
        }
    }

    func testExtraFieldsRejected() {
        let json = """
        {"type":"pair_request","version":1,"device_id":"phone-1","device_name":"My Phone","platform":"android","token":"abc","device_cert_fingerprint":"deadbeef","extra":"nope"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testPairResultSuccessRequiresMacName() {
        let json = """
        {"type":"pair_result","version":1,"device_id":"phone-1","success":true}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testPairResultFailureRequiresReason() {
        let json = """
        {"type":"pair_result","version":1,"device_id":"phone-1","success":false}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testInvalidJSON() {
        XCTAssertThrowsError(try SignalingParser.parse("not json")) { _ in }
    }
}
