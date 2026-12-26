package com.mirroring.android.media

import java.security.InvalidKeyException
import java.security.NoSuchAlgorithmException
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/// HKDF-SHA256 implemented by hand per RFC 5869 using javax.crypto.Mac HmacSHA256.
/// Android (API 29) does not expose a public HKDF primitive, so we build it from HMAC-SHA256.
object HkdfSha256 {
    private const val HASH_LEN = 32 // SHA-256 output size in bytes

    /// RFC 5869 Extract: PRK = HMAC-Hash(salt, IKM)
    private fun extract(salt: ByteArray, ikm: ByteArray): ByteArray {
        return hmacSha256(salt, ikm)
    }

    /// RFC 5869 Expand: OKM = T(1) || T(2) || ... where T(i) = HMAC-Hash(PRK, T(i-1) || info || i)
    private fun expand(prk: ByteArray, info: ByteArray, length: Int): ByteArray {
        val numBlocks = (length + HASH_LEN - 1) / HASH_LEN
        val result = ByteArray(numBlocks * HASH_LEN)
        var tPrev = ByteArray(0)
        for (i in 1..numBlocks) {
            val tInput = ByteArray(tPrev.size + info.size + 1)
            var pos = 0
            System.arraycopy(tPrev, 0, tInput, pos, tPrev.size)
            pos += tPrev.size
            System.arraycopy(info, 0, tInput, pos, info.size)
            pos += info.size
            tInput[pos] = i.toByte()
            val t = hmacSha256(prk, tInput)
            val copyLen = minOf(HASH_LEN, length - (i - 1) * HASH_LEN)
            System.arraycopy(t, 0, result, (i - 1) * HASH_LEN, copyLen)
            tPrev = t
        }
        return result.copyOfRange(0, length)
    }

    /// Derive keying material from IKM using HKDF-SHA256.
    /// - salt: non-null salt bytes (may be empty array for no salt)
    /// - info: context/application specific information (may be empty)
    /// - outputByteCount: desired output length in bytes
    fun derive(secret: ByteArray, salt: ByteArray, info: ByteArray, outputByteCount: Int): ByteArray {
        val prk = extract(salt, secret)
        return expand(prk, info, outputByteCount)
    }

    private fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        try {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(key, "HmacSHA256"))
            mac.update(data)
            return mac.doFinal()
        } catch (e: NoSuchAlgorithmException) {
            throw IllegalStateException("HmacSHA256 not available", e)
        } catch (e: InvalidKeyException) {
            throw IllegalStateException("Invalid HMAC key", e)
        }
    }

    /// RFC 5869 test vector 1 (RFC 5869, Section A.1):
    /// IKM = 0x0b * 22, salt = 0x000102...0c, info = 0xf0f1...f9, L = 42
    /// Expected OKM = 0x3cb25f25faacd57a90434f64d0362f2a...
    val RFC5869_TEST_IKM = ByteArray(22) { 0x0b.toByte() }
    val RFC5869_TEST_SALT = byteArrayOf(0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c)
    val RFC5869_TEST_INFO = byteArrayOf(0xf0.toByte(), 0xf1.toByte(), 0xf2.toByte(), 0xf3.toByte(), 0xf4.toByte(), 0xf5.toByte(), 0xf6.toByte(), 0xf7.toByte(), 0xf8.toByte(), 0xf9.toByte())
    val RFC5869_TEST_OUTPUT_LEN = 42
    val RFC5869_TEST_OKM: ByteArray by lazy {
        hexToBytes("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
    }

    fun hexToBytes(hex: String): ByteArray {
            require(hex.length % 2 == 0) { "odd hex length" }
            return ByteArray(hex.length / 2) { i ->
                hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
            }
        }

    fun bytesToHex(bytes: ByteArray): String = buildString(bytes.size * 2) {
        for (b in bytes) append("%02x".format(b.toInt() and 0xFF))
    }
}
