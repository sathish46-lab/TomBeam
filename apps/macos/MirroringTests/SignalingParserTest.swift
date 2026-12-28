import XCTest
import CryptoKit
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

    // MARK: - Clipboard sync tests

    private let clipId = "01234567-89ab-cdef-0123-456789abcdef"
    private let textData = "Hello, clipboard!"
    private let textSha256 = "1b5bf7e4c0b9e8c8f3a2d1e0f9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0"

    func testValidClipboardSyncInlineText() throws {
        let data = textData.data(using: .utf8)!
        let sha = SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()
        let json = """
        {"type":"clipboard_sync","version":3,"device_id":"phone-device-1","clip_id":"\(clipId)","origin":"android","formats":[{"mime":"text/plain","size":\(data.count),"sha256":"\(sha)","data":"\(data.base64EncodedString())"}],"total_chunks":0}
        """
        let message = try SignalingParser.parse(json)
        guard case .clipboardSync(let sync) = message else {
            return XCTFail("Expected clipboard_sync")
        }
        XCTAssertEqual(sync.clipId, clipId)
        XCTAssertEqual(sync.origin, "android")
        XCTAssertEqual(sync.formats.count, 1)
        XCTAssertEqual(sync.formats[0].mime, "text/plain")
        XCTAssertEqual(sync.formats[0].data, data)
        XCTAssertEqual(sync.totalChunks, 0)
    }

    func testValidClipboardSyncWithChunks() throws {
        let badSha = String(repeating: "a", count: 64)
        let json = """
        {"type":"clipboard_sync","version":3,"device_id":"mac-device-1","session_id":"\(sessionId)","clip_id":"\(clipId)","origin":"macos","formats":[{"mime":"image/png","size":100000,"sha256":"\(badSha)"}],"total_chunks":3}
        """
        let message = try SignalingParser.parse(json)
        guard case .clipboardSync(let sync) = message else {
            return XCTFail("Expected clipboard_sync")
        }
        XCTAssertEqual(sync.sessionId, sessionId)
        XCTAssertEqual(sync.origin, "macos")
        XCTAssertEqual(sync.formats[0].mime, "image/png")
        XCTAssertEqual(sync.totalChunks, 3)
        XCTAssertNil(sync.formats[0].data)
    }

    func testValidClipboardChunk() throws {
        let chunkData = Data([1, 2, 3, 4])
        let sha = SHA256.hash(data: chunkData).compactMap { String(format: "%02x", $0) }.joined()
        let json = """
        {"type":"clipboard_chunk","version":3,"device_id":"phone-device-1","session_id":"\(sessionId)","clip_id":"\(clipId)","format_index":0,"index":1,"total":3,"data":"\(chunkData.base64EncodedString())","sha256":"\(sha)"}
        """
        let message = try SignalingParser.parse(json)
        guard case .clipboardChunk(let chunk) = message else {
            return XCTFail("Expected clipboard_chunk")
        }
        XCTAssertEqual(chunk.clipId, clipId)
        XCTAssertEqual(chunk.formatIndex, 0)
        XCTAssertEqual(chunk.index, 1)
        XCTAssertEqual(chunk.total, 3)
        XCTAssertEqual(chunk.data, chunkData)
    }

    func testRejectClipboardSyncBadMime() throws {
        let json = """
        {"type":"clipboard_sync","version":3,"device_id":"phone-device-1","clip_id":"\(clipId)","origin":"android","formats":[{"mime":"application/pdf","size":10,"sha256":"\(String(repeating: "a", count: 64))"}],"total_chunks":0}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { error in
            XCTAssertEqual(error as? SignalingError, .invalidField("mime"))
        }
    }

    func testRejectClipboardSyncOversizeText() throws {
        let json = """
        {"type":"clipboard_sync","version":3,"device_id":"phone-device-1","clip_id":"\(clipId)","origin":"android","formats":[{"mime":"text/plain","size":2000000,"sha256":"\(String(repeating: "a", count: 64))"}],"total_chunks":0}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testRejectClipboardSyncBadHash() throws {
        let json = """
        {"type":"clipboard_sync","version":3,"device_id":"phone-device-1","clip_id":"\(clipId)","origin":"android","formats":[{"mime":"text/plain","size":10,"sha256":"invalid","data":"dGVzdA=="}],"total_chunks":0}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testRejectClipboardChunkBadHash() throws {
        let json = """
        {"type":"clipboard_chunk","version":3,"device_id":"phone-device-1","clip_id":"\(clipId)","format_index":0,"index":0,"total":1,"data":"dGVzdA==","sha256":"\(String(repeating: "b", count: 64))"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }

    func testRejectClipboardSyncExtraFields() throws {
        let json = """
        {"type":"clipboard_sync","version":3,"device_id":"phone-device-1","clip_id":"\(clipId)","origin":"android","formats":[{"mime":"text/plain","size":10,"sha256":"\(String(repeating: "a", count: 64))"}],"total_chunks":0,"extra":"nope"}
        """
        XCTAssertThrowsError(try SignalingParser.parse(json)) { _ in }
    }
}
