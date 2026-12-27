package com.mirroring.android

import com.mirroring.android.network.QrPayload
import com.mirroring.android.network.ProtocolParser
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class ProtocolParserTest {

    private val fingerprint = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    private val token = "AbCdEf1234567890AbCdEf1234567890AbCdEf1234567890AbCdEf12"

    @Test
    fun parseValidPairRequest() {
        val json = """{"type":"pair_request","version":3,"device_id":"phone-device-1","device_name":"Pixel 8","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint"}"""
        val req = ProtocolParser.parsePairRequest(json)
        assertEquals("pair_request", req.type)
        assertEquals(3, req.version)
        assertEquals("phone-device-1", req.deviceId)
        assertEquals("Pixel 8", req.deviceName)
        assertEquals("android", req.platform)
        assertEquals(token, req.token)
        assertEquals(fingerprint, req.deviceCertFingerprint)
    }

    @Test
    fun parseValidPairRequestWithCheckCode() {
        val json = """{"type":"pair_request","version":3,"device_id":"phone-device-1","device_name":"Pixel 8","platform":"android","token":"189332574","device_cert_fingerprint":"$fingerprint"}"""
        val req = ProtocolParser.parsePairRequest(json)
        assertEquals("189332574", req.token)
    }

    @Test
    fun rejectUnknownType() {
        val json = """{"type":"device_announce","version":1,"device_id":"phone-device-1"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectWrongVersion() {
        val json = """{"type":"pair_request","version":1,"device_id":"phone-device-1","device_name":"Pixel","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectMissingDeviceId() {
        val json = """{"type":"pair_request","version":3,"device_name":"Pixel","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectExtraFields() {
        val json = """{"type":"pair_request","version":3,"device_id":"phone-device-1","device_name":"Pixel","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint","zzz":1}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectMissingFingerprint() {
        val json = """{"type":"pair_request","version":3,"device_id":"phone-device-1","device_name":"Pixel","platform":"android","token":"$token"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun parseValidPairResultSuccess() {
        val json = """{"type":"pair_result","version":3,"device_id":"phone-device-1","success":true,"mac_name":"My Mac"}"""
        val res = ProtocolParser.parsePairResult(json)
        assertTrue(res.success)
        assertEquals("My Mac", res.macName)
        assertNull(res.reason)
    }

    @Test
    fun parseValidPairResultFailure() {
        val json = """{"type":"pair_result","version":3,"device_id":"phone-device-1","success":false,"reason":"expired_token"}"""
        val res = ProtocolParser.parsePairResult(json)
        assertFalse(res.success)
        assertEquals("expired_token", res.reason)
        assertNull(res.macName)
    }

    @Test
    fun pairResultSuccessRequiresMacName() {
        val json = """{"type":"pair_result","version":3,"device_id":"phone-device-1","success":true}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairResult(json) }
    }

    @Test
    fun pairResultFailureRequiresReason() {
        val json = """{"type":"pair_result","version":3,"device_id":"phone-device-1","success":false}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairResult(json) }
    }

    @Test
    fun pairResultRejectsExtraFields() {
        val json = """{"type":"pair_result","version":3,"device_id":"phone-device-1","success":true,"mac_name":"My Mac","extra":1}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairResult(json) }
    }

    @Test
    fun parseValidQrPayload() {
        val json = """{"v":1,"mac_device_id":"mac-device-1","fingerprint_sha256":"$fingerprint","token":"$token","expires_at":"2026-12-21T12:00:00Z"}"""
        val qr = ProtocolParser.parseQrPayload(json)
        assertEquals(1, qr.v)
        assertEquals("mac-device-1", qr.macDeviceId)
        assertEquals(fingerprint, qr.fingerprintSha256)
        assertEquals(token, qr.token)
        assertEquals("2026-12-21T12:00:00Z", qr.expiresAt)
    }

    @Test
    fun rejectQrMissingFields() {
        val json = """{"v":1,"mac_device_id":"mac-device-1","fingerprint_sha256":"$fingerprint","token":"$token"}"""
        assertFailsWith<Exception> { ProtocolParser.parseQrPayload(json) }
    }

    @Test
    fun rejectQrWrongVersion() {
        val json = """{"v":2,"mac_device_id":"mac-device-1","fingerprint_sha256":"$fingerprint","token":"$token","expires_at":"2026-12-21T12:00:00Z"}"""
        assertFailsWith<Exception> { ProtocolParser.parseQrPayload(json) }
    }

    @Test
    fun rejectQrExtraFields() {
        val json = """{"v":1,"mac_device_id":"mac-device-1","fingerprint_sha256":"$fingerprint","token":"$token","expires_at":"2026-12-21T12:00:00Z","zzz":1}"""
        assertFailsWith<Exception> { ProtocolParser.parseQrPayload(json) }
    }

    @Test
    fun rejectMalformedJson() {
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest("{not json") }
        assertFailsWith<Exception> { ProtocolParser.parsePairResult("") }
        assertFailsWith<Exception> { ProtocolParser.parseQrPayload("[1,2]") }
    }

    @Test
    fun rejectQrBadFingerprintCase() {
        val json = """{"v":1,"mac_device_id":"mac-device-1","fingerprint_sha256":"${fingerprint.uppercase()}","token":"$token","expires_at":"2026-12-21T12:00:00Z"}"""
        assertFailsWith<Exception> { ProtocolParser.parseQrPayload(json) }
    }

    private val keyHex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    private val saltHex = "a1b2c3d4"
    private val videoJson = """{"codec":"h264","profile":"constrained_baseline","level":40,"width":1080,"height":1920,"fps":30,"bitrate_bps":6000000,"keyframe_interval_ms":2000}"""
    private val audioJson = """{"codec":"aac_lc","sample_rate":48000,"channels":1,"bitrate_bps":128000}"""

    @Test
    fun parseValidSessionOffer() {
        val json = """{"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"session-1234","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":$videoJson,"audio":$audioJson,"security":{"ssrc":305419896}}"""
        val offer = ProtocolParser.parseSessionOffer(json)
        assertEquals("session-1234", offer.sessionId)
        assertEquals("android_to_mac", offer.direction)
        assertEquals("wifi", offer.transport)
        assertEquals(19001, offer.mediaPort)
        assertEquals("h264", offer.video.codec)
        assertEquals(1080, offer.video.width)
        assertEquals(6_000_000, offer.video.bitrateBps)
        assertEquals("aac_lc", offer.audio.codec)
        assertEquals(305419896L, offer.security.ssrc)
    }

    @Test
    fun parseValidSessionAnswer() {
        val json = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"wifi","media_port":19002,"video":$videoJson,"audio":$audioJson,"security":{"token":"$token"}}"""
        val answer = ProtocolParser.parseSessionAnswer(json)
        assertEquals("session-1234", answer.sessionId)
        assertEquals(19002, answer.mediaPort)
        assertEquals("h264", answer.video.codec)
        assertEquals(token, answer.security.token)
    }

    @Test
    fun rejectSessionAnswerMissingMediaToken() {
        val json = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"wifi","media_port":19002,"video":$videoJson,"audio":$audioJson}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionAnswer(json) }
        val shortToken = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"wifi","media_port":19002,"video":$videoJson,"audio":$audioJson,"security":{"token":"short"}}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionAnswer(shortToken) }
        val extraSecurity = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"wifi","media_port":19002,"video":$videoJson,"audio":$audioJson,"security":{"token":"$token","extra":1}}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionAnswer(extraSecurity) }
    }

    @Test
    fun parseValidSessionAnswerWithOptionalMediaSecretWifi() {
        val json = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"wifi","media_port":19002,"video":$videoJson,"audio":$audioJson,"security":{"token":"$token","media_secret_hex":"$keyHex"}}"""
        val answer = ProtocolParser.parseSessionAnswer(json)
        assertEquals(token, answer.security.token)
        assertEquals(keyHex, answer.security.mediaSecretHex)
    }

    @Test
    fun parseValidSessionAnswerUdpRequiresMediaSecret() {
        val json = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"udp","media_port":19002,"video":$videoJson,"audio":$audioJson,"security":{"token":"$token","media_secret_hex":"$keyHex"}}"""
        val answer = ProtocolParser.parseSessionAnswer(json)
        assertEquals("udp", answer.transport)
        assertEquals(token, answer.security.token)
        assertEquals(keyHex, answer.security.mediaSecretHex)
    }

    @Test
    fun rejectSessionAnswerUdpMissingMediaSecret() {
        val json = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"udp","media_port":19002,"video":$videoJson,"audio":$audioJson,"security":{"token":"$token"}}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionAnswer(json) }
    }

    @Test
    fun rejectSessionAnswerUdpBadMediaSecret() {
        val json = """{"type":"session_answer","version":3,"device_id":"mac-device-1","session_id":"session-1234","transport":"udp","media_port":19002,"video":$videoJson,"audio":$audioJson,"security":{"token":"$token","media_secret_hex":"short"}}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionAnswer(json) }
    }

    @Test
    fun parseValidKeyframeRequestAndLifecycle() {
        val keyframe = ProtocolParser.parseKeyframeRequest(
            """{"type":"keyframe_request","version":3,"device_id":"mac-device-1","session_id":"session-1234","ssrc":305419896,"reason":"packet_loss"}"""
        )
        assertEquals("packet_loss", keyframe.reason)
        assertEquals(305419896L, keyframe.ssrc)

        val stopped = ProtocolParser.parseSessionStopped(
            """{"type":"session_stopped","version":3,"device_id":"phone-device-1","session_id":"session-1234","reason":"user_stopped"}"""
        )
        assertEquals("user_stopped", stopped.reason)

        val failed = ProtocolParser.parseConnectionFailed(
            """{"type":"connection_failed","version":3,"device_id":"mac-device-1","session_id":"session-1234","code":"media_failed","message":"Media did not start."}"""
        )
        assertEquals("media_failed", failed.code)
        assertEquals("Media did not start.", failed.message)

        val unpaired = ProtocolParser.parseConnectionFailed(
            """{"type":"connection_failed","version":3,"device_id":"mac-device-1","session_id":"session-1234","code":"unpaired_device","message":"Mac does not recognise this phone. Pair again."}"""
        )
        assertEquals("unpaired_device", unpaired.code)
    }

    @Test
    fun rejectV1AndSdpInSessionMessages() {
        val sdpOffer = """{"type":"session_offer","version":1,"device_id":"phone-device-1","session_id":"session-1234","direction":"android_to_mac","sdp":"v=0"}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionOffer(sdpOffer) }
        val sdpV2 = """{"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"session-1234","direction":"android_to_mac","sdp":"v=0"}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionOffer(sdpV2) }
    }

    @Test
    fun rejectMalformedSessionOfferFields() {
        val missingSecurity = """{"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"session-1234","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":$videoJson,"audio":$audioJson}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionOffer(missingSecurity) }
        val badKey = """{"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"session-1234","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":$videoJson,"audio":$audioJson,"security":{"key_hex":"abcd","salt_hex":"$saltHex","ssrc":1}}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionOffer(badKey) }
        val badFps = videoJson.replace("\"fps\":30", "\"fps\":145")
        val tooFast = """{"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"session-1234","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":$badFps,"audio":$audioJson,"security":{"key_hex":"$keyHex","salt_hex":"$saltHex","ssrc":1}}"""
        assertFailsWith<Exception> { ProtocolParser.parseSessionOffer(tooFast) }
    }

    @Test
    fun parseSessionMessageDispatch() {
        val json = """{"type":"session_offer","version":3,"device_id":"phone-device-1","session_id":"session-1234","direction":"android_to_mac","transport":"wifi","media_port":19001,"video":$videoJson,"audio":$audioJson,"security":{"ssrc":305419896}}"""
        val message = ProtocolParser.parseSessionMessage(json)
        assertTrue(message is com.mirroring.android.network.SessionOffer)
    }

    private fun assertNull(value: Any?) {
        assertEquals(null, value)
    }
}
