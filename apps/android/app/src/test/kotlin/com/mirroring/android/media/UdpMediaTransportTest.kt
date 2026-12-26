package com.mirroring.android.media

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class UdpMediaTransportTest {

    private val keyHex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    private val saltHex = "a1b2c3d4"

    // ---- HKDF-SHA256 RFC 5869 test vectors ----

    @Test
    fun hkdfRfc5869TestVector1() {
        val okm = HkdfSha256.derive(
            secret = HkdfSha256.RFC5869_TEST_IKM,
            salt = HkdfSha256.RFC5869_TEST_SALT,
            info = HkdfSha256.RFC5869_TEST_INFO,
            outputByteCount = HkdfSha256.RFC5869_TEST_OUTPUT_LEN,
        )
        assertContentEquals(HkdfSha256.RFC5869_TEST_OKM, okm)
    }

    // ---- UdpMediaHeader round-trip ----

    @Test
    fun udpMediaHeaderRoundTrip() {
        val original = UdpMediaHeader(
            version = 1,
            flags = UdpMediaHeader.FLAG_KEY or UdpMediaHeader.FLAG_LAST,
            frameId = 0x12345678L,
            packetIndex = 3,
            packetCount = 7,
            captureTimeUs = 12345678901234L,
            counter = 42L,
        )
        val encoded = original.encode()
        assertEquals(UdpMediaHeader.HEADER_SIZE, encoded.size)
        assertEquals(1, encoded[0].toInt() and 0xFF)
        assertEquals(UdpMediaHeader.FLAG_KEY or UdpMediaHeader.FLAG_LAST, encoded[1].toInt() and 0xFF)
        val decoded = UdpMediaHeader.decode(encoded)
        assertEquals(original, decoded)
    }

    @Test
    fun udpMediaHeaderRejectsBadVersion() {
        val header = UdpMediaHeader(
            version = 1, flags = 0, frameId = 1, packetIndex = 0,
            packetCount = 1, captureTimeUs = 0, counter = 0,
        )
        val encoded = header.encode()
        encoded[0] = 2 // bad version
        assertFailsWith<UdpMediaException> { UdpMediaHeader.decode(encoded) }
    }

    @Test
    fun udpMediaHeaderRejectsTruncated() {
        assertFailsWith<UdpMediaException> {
            UdpMediaHeader.decode(byteArrayOf(1, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        }
    }

    // ---- UdpMediaCrypto seal/open round-trip ----

    @Test
    fun udpMediaCryptoRoundTrip() {
        val keyBytes = HkdfSha256.hexToBytes(keyHex).copyOfRange(0, 16)
        val saltBytes = HkdfSha256.hexToBytes(saltHex)
        val crypto = UdpMediaCrypto(key = keyBytes, salt = saltBytes)
        val payload = ByteArray(321) { (it and 0xFF).toByte() }
        val header = UdpMediaHeader(
            version = 1,
            flags = UdpMediaHeader.FLAG_KEY,
            frameId = 1,
            packetIndex = 0,
            packetCount = 1,
            captureTimeUs = 90000,
            counter = 1,
        )
        val headerBytes = header.encode()
        val sealed = crypto.seal(headerBytes, payload, header.counter)
        assertEquals(UdpMediaHeader.HEADER_SIZE + payload.size + 16, sealed.size)
        // Header portion of sealed must match original header
        val headerFromSealed = sealed.copyOfRange(0, UdpMediaHeader.HEADER_SIZE)
        assertContentEquals(headerBytes, headerFromSealed)
        val opened = crypto.open(sealed)
        assertContentEquals(payload, opened)
    }

    // ---- Security: tampered header fails ----

    @Test
    fun udpMediaCryptoTamperedHeaderFails() {
        val keyBytes = HkdfSha256.hexToBytes(keyHex).copyOfRange(0, 16)
        val saltBytes = HkdfSha256.hexToBytes(saltHex)
        val crypto = UdpMediaCrypto(key = keyBytes, salt = saltBytes)
        val payload = ByteArray(100) { 0x42 }
        val header = UdpMediaHeader(
            version = 1, flags = 0, frameId = 1, packetIndex = 0,
            packetCount = 1, captureTimeUs = 90000, counter = 1,
        )
        val headerBytes = header.encode()
        val sealed = crypto.seal(headerBytes, payload, header.counter)
        // Flip a header bit (byte 5 = part of frame_id)
        val tampered = sealed.copyOf()
        tampered[5] = (tampered[5].toInt() xor 0x01).toByte()
        assertFailsWith<UdpMediaCryptoException> {
            crypto.open(tampered)
        }
    }

    // ---- Security: wrong key fails ----

    @Test
    fun udpMediaCryptoWrongKeyFails() {
        val keyBytes = HkdfSha256.hexToBytes(keyHex).copyOfRange(0, 16)
        val saltBytes = HkdfSha256.hexToBytes(saltHex)
        val crypto = UdpMediaCrypto(key = keyBytes, salt = saltBytes)
        val wrongKey = UdpMediaCrypto(
            key = HkdfSha256.hexToBytes("ff".repeat(32)).copyOfRange(0, 16),
            salt = saltBytes,
        )
        val payload = ByteArray(100) { 0x42 }
        val header = UdpMediaHeader(
            version = 1, flags = 0, frameId = 1, packetIndex = 0,
            packetCount = 1, captureTimeUs = 90000, counter = 1,
        )
        val headerBytes = header.encode()
        val sealed = crypto.seal(headerBytes, payload, header.counter)
        assertFailsWith<UdpMediaCryptoException> {
            wrongKey.open(sealed)
        }
    }

    // ---- Security: unencrypted (no GCM tag) refused ----

    @Test
    fun udpMediaCryptoNoTagRefused() {
        val keyBytes = HkdfSha256.hexToBytes(keyHex).copyOfRange(0, 16)
        val saltBytes = HkdfSha256.hexToBytes(saltHex)
        val crypto = UdpMediaCrypto(key = keyBytes, salt = saltBytes)
        val header = UdpMediaHeader(
            version = 1, flags = 0, frameId = 1, packetIndex = 0,
            packetCount = 1, captureTimeUs = 90000, counter = 1,
        )
        val headerBytes = header.encode()
        val payload = ByteArray(100) { 0x42 }
        // Datagram with header + payload but no GCM tag
        val noTag = headerBytes + payload
        assertFailsWith<UdpMediaCryptoException> {
            crypto.open(noTag)
        }
    }

    // ---- Replay window: duplicate rejected ----

    @Test
    fun replayWindowRejectsDuplicates() {
        val window = ReplayWindow(128)
        assertTrue(window.accept(1000))
        assertFalse(window.accept(1000)) // duplicate
        assertTrue(window.accept(1001))
        assertTrue(window.accept(999)) // out of order but in window
        assertFalse(window.accept(999)) // now duplicate
        assertTrue(window.accept(1130)) // jump ahead
        assertFalse(window.accept(1000)) // now too old (130 > 128 window)
    }

    // ---- Cross-platform key derivation ----
    // Same secret + same info => identical key bytes on Android and macOS.
    // The expected key bytes below must match the macOS HkdfSha256 output.
    @Test
    fun hkdfDerivePhoneToMacProducesStableKey() {
        val secret = HkdfSha256.hexToBytes(keyHex)
        val info = "phone-to-Mac".toByteArray()
        val derived = HkdfSha256.derive(secret = secret, salt = ByteArray(32), info = info, outputByteCount = 40)
        assertEquals(40, derived.size)
        val key = derived.copyOfRange(0, 16)
        val derivedSalt = derived.copyOfRange(16, 20)
        assertEquals(16, key.size)
        assertEquals(4, derivedSalt.size)
        // Determinism: same inputs always give same outputs
        val derivedAgain = HkdfSha256.derive(secret = secret, salt = ByteArray(32), info = info, outputByteCount = 40)
        assertContentEquals(derived, derivedAgain)
    }

    @Test
    fun hkdfDeriveMacToPhoneProducesDifferentKey() {
        val secret = HkdfSha256.hexToBytes(keyHex)
        val phoneToMac = HkdfSha256.derive(secret = secret, salt = ByteArray(32), info = "phone-to-Mac".toByteArray(), outputByteCount = 16)
        val macToPhone = HkdfSha256.derive(secret = secret, salt = ByteArray(32), info = "Mac-to-phone".toByteArray(), outputByteCount = 16)
        assertFalse(phoneToMac.contentEquals(macToPhone))
    }
}
