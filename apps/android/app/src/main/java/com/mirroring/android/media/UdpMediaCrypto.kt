package com.mirroring.android.media

import java.security.SecureRandom
import java.security.MessageDigest
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/// AES-128-GCM crypto for UDP media packets.
///
/// The UDP header (26 bytes) is transmitted in the clear and used as
/// AAD. The nonce is 4-byte direction salt + 8-byte packet counter.
/// Keys are derived via HKDF-SHA256 from the per-session media secret.
class UdpMediaCrypto internal constructor(
    private val key: ByteArray,
    private val salt: ByteArray,
) {
    init {
        if (key.size != 16) throw UdpMediaCryptoException("media key must be 16 bytes (AES-128)")
        if (salt.size != 4) throw UdpMediaCryptoException("media salt must be 4 bytes")
    }

    /// Seal: encrypt payload, authenticate header as AAD.
    /// Returns headerBytes + ciphertext + 16-byte GCM tag.
    fun seal(headerBytes: ByteArray, payload: ByteArray, counter: Long): ByteArray {
        if (payload.size > 1158) {
            throw UdpMediaCryptoException("payload too large")
        }
        val nonce = buildNonce(salt, counter)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(headerBytes)
        val ciphertext = cipher.doFinal(payload)
        return headerBytes + ciphertext
    }

    /// Open: verify GCM tag, decrypt payload.
    /// The header (first 26 bytes of datagram) is extracted and used as AAD.
    fun open(datagram: ByteArray): ByteArray {
        if (datagram.size < UdpMediaHeader.HEADER_SIZE + 16) {
            throw UdpMediaCryptoException("truncated datagram")
        }
        val headerBytes = datagram.copyOfRange(0, UdpMediaHeader.HEADER_SIZE)
        val ciphertext = datagram.copyOfRange(UdpMediaHeader.HEADER_SIZE, datagram.size - 16)
        val tag = datagram.copyOfRange(datagram.size - 16, datagram.size)
        val nonce = buildNonce(salt, readLong(headerBytes, 18)) // counter at offset 18
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(headerBytes)
        return try {
            cipher.doFinal(ciphertext + tag)
        } catch (e: AEADBadTagException) {
            throw UdpMediaCryptoException("authentication failed", e)
        }
    }

    private fun buildNonce(salt: ByteArray, counter: Long): ByteArray {
        val nonce = ByteArray(12)
        System.arraycopy(salt, 0, nonce, 0, 4)
        // counter is 8 bytes, big-endian, fills nonce[4..11]
        for (i in 0 until 8) {
            nonce[4 + i] = ((counter ushr (56 - i * 8)) and 0xFFL).toByte()
        }
        return nonce
    }

    /// Read an 8-byte big-endian long from bytes at offset.
    fun readLong(bytes: ByteArray, offset: Int): Long {
        var value: Long = 0
        for (i in 0 until 8) {
            value = (value shl 8) or (bytes[offset + i].toLong() and 0xFF)
        }
        return value
    }

    companion object {
        private val random = SecureRandom()

        fun generateKey(): ByteArray = ByteArray(16).also { random.nextBytes(it) }
        fun generateSalt(): ByteArray = ByteArray(4).also { random.nextBytes(it) }

        fun keyHex(key: ByteArray): String = buildString(key.size * 2) {
            for (b in key) append("%02x".format(b.toInt() and 0xFF))
        }

        fun saltHex(salt: ByteArray): String = buildString(salt.size * 2) {
            for (b in salt) append("%02x".format(b.toInt() and 0xFF))
        }

        /// HKDF-SHA256 (RFC 5869) with zero salt. Derives a 16-byte AES key
        /// and 4-byte packet salt from the 32-byte media secret.
        fun derive(secret: ByteArray, info: String): UdpMediaCrypto {
            require(secret.size == 32) { "media secret must be 32 bytes" }
            val prk = hkdfExtract(secret, info)
            val expanded = hkdfExpand(prk, info, 20)
            val key = expanded.copyOfRange(0, 16)
            val salt = expanded.copyOfRange(16, 20)
            return UdpMediaCrypto(key = key, salt = salt)
        }

        private fun hkdfExtract(ikm: ByteArray, info: String): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(ByteArray(32), "HmacSHA256")) // zero salt
            return mac.doFinal(ikm)
        }

        private fun hkdfExpand(prk: ByteArray, info: String, length: Int): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(prk, "HmacSHA256"))
            val infoBytes = info.toByteArray(Charsets.UTF_8)
            val output = ByteArray(length)
            var t = ByteArray(0)
            var counter = 1
            var offset = 0
            while (offset < length) {
                mac.update(t)
                mac.update(infoBytes)
                mac.update(counter.toByte())
                t = mac.doFinal()
                val copy = minOf(t.size, length - offset)
                System.arraycopy(t, 0, output, offset, copy)
                offset += copy
                counter++
            }
            return output
        }
    }
}

class UdpMediaCryptoException(message: String, cause: Throwable? = null) : Exception(message, cause)
