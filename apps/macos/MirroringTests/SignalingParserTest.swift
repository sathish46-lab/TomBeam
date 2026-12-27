import XCTest
@testable import Mirroring

final class SignalingParserTest: XCTestCase {
    private let fingerprint = String(repeating: "ab", count: 32)
    private let token = "AbCdEf1234567890AbCdEf1234567890AbCdEf1234567890AbCdEf12"
    private let sessionId = "session-1234"
    private let videoJSON = """
    {"codec":"h264","profile":"constrained_baseline","level":40,"width":1080,"height":1920,"fps":30,"bitrate_bps":6000000,"keyframe_interval_ms":2000}
    """
    private let audioJSON = """
    {"codec":"aac_lc","sample_rate":48000,"channels":1,"bitrate_bps":128000}
    """
    private let securityJSON = """
    {"ssrc":305419896}
    """

    func testValidPairRequest() throws {
        let json = """
        {"type":"pair_request","version":3,"device_id":"phone-device-1","device_name":"My Phone","platform":"android","token":"\(token)","device_cert_fingerprint":"\(fingerprint)"}
        """
        let message = try SignalingParser.parse(json)
        switch message {
        case .pairRequest(let req):
            XCTAssertEqual(req.deviceId, "phone-device-1")
            XCTAssertEqual(req.token, token)
            XCTAssertEqual(req.deviceCertFingerprint, fingerprint)
        default:
            XCTFail("Expected pair_request")
        }
    }

    func testValidPairResultSuccess() throws {
        let json = """
        {"type":"pair_result","version":3,"device_id":"phone-device-1","success":true,"mac_name":"My Mac"}
        """
        let message = try SignalingParser.parse(json)
        switch message {
        case .pairResult(let res):
            XCTAssertTrue(res.success)
            XCTAssertEqual(res.macName, "My Mac")
            XCTAssertNil(res.reason)
        default:
            XCTFail("Expected pair_result")
        }
    }

    func testValidPairResultFailure() throws {
        let json = """
        {"type":"pair_result","version":3,"device_id":"phone-device-1","success":false,"reason":"invalid_token"}
        """
        let message = try SignalingParser.parse(json)
        switch message {
        case .pairResult(let res):
            XCTAssertFalse(res.success)
            XCTAssertEqual(res.reason, "invalid_token")
            XCTAssertNil(res.macName)
        default:
            XCTFail("Expected pair_result")
        }
    }

    func testValidSessionOffer() throws {
        let json = """
        {"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"\(sessionId)","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":\(videoJSON),"audio":\(audioJSON),"security":\(securityJSON)}
        """
        let message = try SignalingParser.parse(json)
        switch message {
        case .sessionOffer(let offer):
            XCTAssertEqual(offer.sessionId, sessionId)
            XCTAssertEqual(offer.direction, "android_to_mac")
            XCTAssertEqual(offer.transport, "wifi")
            XCTAssertEqual(offer.mediaPort, 19001)
            XCTAssertEqual(offer.video.codec, "h264")
            XCTAssertEqual(offer.video.width, 1080)
            XCTAssertEqual(offer.video.bitrateBps, 6_000_000)
            XCTAssertEqual(offer.audio.codec, "aac_lc")
            XCTAssertEqual(offer.security.ssrc, 305419896)
            XCTAssertEqual(offer.security.ssrc, 305419896)
        default:
            XCTFail("Expected session_offer")
        }
    }

    func testValidSessionAnswerAndKeyframeRequest() throws {
        let answerJSON = """
        {"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","transport":"wifi","media_port":19002,"video":\(videoJSON),"audio":\(audioJSON),"security":{"token":"\(token)"}}
        """
        guard case .sessionAnswer(let answer) = try SignalingParser.parse(answerJSON) else {
            return XCTFail("Expected session_answer")
        }
        XCTAssertEqual(answer.sessionId, sessionId)
        XCTAssertEqual(answer.mediaPort, 19002)
        XCTAssertEqual(answer.security.token, token)
        XCTAssertNil(answer.security.mediaSecretHex)

        let keyframeJSON = """
        {"type":"keyframe_request","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","ssrc":305419896,"reason":"packet_loss"}
        """
        guard case .keyframeRequest(let request) = try SignalingParser.parse(keyframeJSON) else {
            return XCTFail("Expected keyframe_request")
        }
        XCTAssertEqual(request.reason, "packet_loss")
        XCTAssertEqual(request.ssrc, 305419896)
    }

    func testValidSessionAnswerWithOptionalMediaSecretWifi() throws {
        let answerJSON = """
        {"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","transport":"wifi","media_port":19002,"video":\(videoJSON),"audio":\(audioJSON),"security":{"token":"\(token)","media_secret_hex":"\(fingerprint)"}}
        """
        guard case .sessionAnswer(let answer) = try SignalingParser.parse(answerJSON) else {
            return XCTFail("Expected session_answer")
        }
        XCTAssertEqual(answer.security.mediaSecretHex, fingerprint)
    }

    func testValidSessionAnswerUdpRequiresMediaSecret() throws {
        let answerJSON = """
        {"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","transport":"udp","media_port":19002,"video":\(videoJSON),"audio":\(audioJSON),"security":{"token":"\(token)","media_secret_hex":"\(fingerprint)"}}
        """
        guard case .sessionAnswer(let answer) = try SignalingParser.parse(answerJSON) else {
            return XCTFail("Expected session_answer")
        }
        XCTAssertEqual(answer.transport, "udp")
        XCTAssertEqual(answer.security.mediaSecretHex, fingerprint)
    }

    func testRejectSessionAnswerUdpMissingMediaSecret() throws {
        let json = """
        {"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","transport":"udp","media_port":19002,"video":\(videoJSON),"audio":\(audioJSON),"security":{"token":"\(token)"}}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json))
    }

    func testRejectSessionAnswerUdpBadMediaSecret() throws {
        let json = """
        {"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","transport":"udp","media_port":19002,"video":\(videoJSON),"audio":\(audioJSON),"security":{"token":"\(token)","media_secret_hex":"short"}}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json))
    }

    func testMissingDeviceId() {
        let json = """
        {"type":"pair_request","version":3,"device_name":"My Phone","platform":"android","token":"\(token)","device_cert_fingerprint":"\(fingerprint)"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { error in
            XCTAssertEqual(error as? SignalingError, .missingDeviceId)
        }
    }

    func testWrongVersion() {
        let json = """
        {"type":"pair_request","version":1,"device_id":"phone-device-1","device_name":"My Phone","platform":"android","token":"\(token)","device_cert_fingerprint":"\(fingerprint)"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { error in
            XCTAssertEqual(error as? SignalingError, .wrongVersion)
        }
    }

    func testUnknownType() {
        let json = """
        {"type":"bogus_message","version":3,"device_id":"phone-device-1","session_id":"\(sessionId)"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { error in
            XCTAssertEqual(error as? SignalingError, .unknownType)
        }
    }

    func testRejectsSdpAndIceCandidate() {
        let offer = """
        {"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"\(sessionId)","direction":"android_to_mac","sdp":"v=0"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(offer))
        let ice = """
        {"type":"ice_candidate","version":3,"device_id":"phone-device-1","session_id":"\(sessionId)","candidate":"candidate:1"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(ice)) { error in
            XCTAssertEqual(error as? SignalingError, .unknownType)
        }
    }

    func testRejectsExtraFields() {
        let json = """
        {"type":"pair_request","version":3,"device_id":"phone-device-1","device_name":"My Phone","platform":"android","token":"\(token)","device_cert_fingerprint":"\(fingerprint)","extra":"nope"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testPairResultSuccessRequiresMacName() {
        let json = """
        {"type":"pair_result","version":3,"device_id":"phone-device-1","success":true}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testPairResultFailureRequiresReason() {
        let json = """
        {"type":"pair_result","version":3,"device_id":"phone-device-1","success":false}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testRejectsMalformedSessionFields() {
        let badKey = """
        {"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"\(sessionId)","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":\(videoJSON),"audio":\(audioJSON),"security":{"ssrc":0}}
        """
        XCTAssertThrowsError(try SignalingParser.parse(badKey))
        let tooFast = videoJSON.replacingOccurrences(of: "\"fps\":30", with: "\"fps\":145")
        let badVideo = """
        {"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"\(sessionId)","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":\(tooFast),"audio":\(audioJSON),"security":\(securityJSON)}
        """
        XCTAssertThrowsError(try SignalingParser.parse(badVideo))
        let answerMissingToken = """
        {"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","transport":"wifi","media_port":19002,"video":\(videoJSON),"audio":\(audioJSON)}
        """
        XCTAssertThrowsError(try SignalingParser.parse(answerMissingToken))
        let answerShortToken = """
        {"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","transport":"wifi","media_port":19002,"video":\(videoJSON),"audio":\(audioJSON),"security":{"token":"short"}}
        """
        XCTAssertThrowsError(try SignalingParser.parse(answerShortToken))
    }

    func testParsesUnpairedDeviceFailureCode() throws {
        let json = """
        {"type":"connection_failed","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","code":"unpaired_device","message":"Mac does not recognise this phone. Pair again."}
        """
        let message = try SignalingParser.parse(json)
        guard case .connectionFailed(let failed) = message else {
            return XCTFail("Expected connection_failed")
        }
        XCTAssertEqual(failed.code, "unpaired_device")
    }

    func testInvalidJSON() {
        XCTAssertThrowsError(try SignalingParser.parse("not json")) { _ in }
    }
}
