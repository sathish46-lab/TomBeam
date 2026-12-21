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
        val json = """{"type":"pair_request","version":1,"device_id":"phone-device-1","device_name":"Pixel 8","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint"}"""
        val req = ProtocolParser.parsePairRequest(json)
        assertEquals("pair_request", req.type)
        assertEquals(1, req.version)
        assertEquals("phone-device-1", req.deviceId)
        assertEquals("Pixel 8", req.deviceName)
        assertEquals("android", req.platform)
        assertEquals(token, req.token)
        assertEquals(fingerprint, req.deviceCertFingerprint)
    }

    @Test
    fun rejectUnknownType() {
        val json = """{"type":"device_announce","version":1,"device_id":"phone-device-1"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectWrongVersion() {
        val json = """{"type":"pair_request","version":2,"device_id":"phone-device-1","device_name":"Pixel","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectMissingDeviceId() {
        val json = """{"type":"pair_request","version":1,"device_name":"Pixel","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectExtraFields() {
        val json = """{"type":"pair_request","version":1,"device_id":"phone-device-1","device_name":"Pixel","platform":"android","token":"$token","device_cert_fingerprint":"$fingerprint","zzz":1}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun rejectMissingFingerprint() {
        val json = """{"type":"pair_request","version":1,"device_id":"phone-device-1","device_name":"Pixel","platform":"android","token":"$token"}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairRequest(json) }
    }

    @Test
    fun parseValidPairResultSuccess() {
        val json = """{"type":"pair_result","version":1,"device_id":"phone-device-1","success":true,"mac_name":"My Mac"}"""
        val res = ProtocolParser.parsePairResult(json)
        assertTrue(res.success)
        assertEquals("My Mac", res.macName)
        assertNull(res.reason)
    }

    @Test
    fun parseValidPairResultFailure() {
        val json = """{"type":"pair_result","version":1,"device_id":"phone-device-1","success":false,"reason":"expired_token"}"""
        val res = ProtocolParser.parsePairResult(json)
        assertFalse(res.success)
        assertEquals("expired_token", res.reason)
        assertNull(res.macName)
    }

    @Test
    fun pairResultSuccessRequiresMacName() {
        val json = """{"type":"pair_result","version":1,"device_id":"phone-device-1","success":true}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairResult(json) }
    }

    @Test
    fun pairResultFailureRequiresReason() {
        val json = """{"type":"pair_result","version":1,"device_id":"phone-device-1","success":false}"""
        assertFailsWith<Exception> { ProtocolParser.parsePairResult(json) }
    }

    @Test
    fun pairResultRejectsExtraFields() {
        val json = """{"type":"pair_result","version":1,"device_id":"phone-device-1","success":true,"mac_name":"My Mac","extra":1}"""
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

    private fun assertNull(value: Any?) {
        assertEquals(null, value)
    }
}
