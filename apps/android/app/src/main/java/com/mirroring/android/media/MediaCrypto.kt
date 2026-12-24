package com.mirroring.android.media

import java.security.SecureRandom
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class MediaCryptoException(message: String, cause: Throwable? = null) : Exception(message, cause)

class MediaCrypto(keyHex: String, saltHex: String) {
    private val key: ByteArray
    private val salt: ByteArray

    init {
        if (!HEX_KEY.matches(keyHex)) throw MediaCryptoException("media key must be 64 lowercase hex chars")
        if (!HEX_SALT.matches(saltHex)) throw MediaCryptoException("media salt must be 8 lowercase hex chars")
        key = hexToBytes(keyHex)
        salt = hexToBytes(saltHex)
    }

    fun seal(header: MediaHeader, payload: ByteArray): ByteArray {
        if (header.payloadLength != payload.size) {
            throw MediaCryptoException("header payload length mismatch")
        }
        if (payload.size > MediaWire.MAX_PAYLOAD_SIZE) {
            throw MediaCryptoException("payload too large")
        }
        val encodedHeader = header.encode()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce(header)))
        cipher.updateAAD(encodedHeader)
        val ciphertext = cipher.doFinal(payload)
        return encodedHeader + ciphertext
    }

    fun open(datagram: ByteArray): OpenedDatagram {
        if (datagram.size < MediaWire.HEADER_SIZE + MediaWire.TAG_SIZE) {
            throw MediaCryptoException("truncated datagram")
        }
        val headerBytes = datagram.copyOfRange(0, MediaWire.HEADER_SIZE)
        val header = MediaHeader.decode(headerBytes)
        if (header.payloadLength > MediaWire.MAX_PAYLOAD_SIZE) {
            throw MediaCryptoException("payload too large")
        }
        val expectedSize = MediaWire.HEADER_SIZE + header.payloadLength + MediaWire.TAG_SIZE
        if (datagram.size != expectedSize) throw MediaCryptoException("datagram length mismatch")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce(header)))
        cipher.updateAAD(headerBytes)
        val plaintext = try {
            cipher.doFinal(datagram, MediaWire.HEADER_SIZE, datagram.size - MediaWire.HEADER_SIZE)
        } catch (e: AEADBadTagException) {
            throw MediaCryptoException("authentication failed", e)
        }
        if (plaintext.size != header.payloadLength) throw MediaCryptoException("plaintext length mismatch")
        return OpenedDatagram(header, plaintext)
    }

    private fun nonce(header: MediaHeader): ByteArray {
        val nonce = ByteArray(12)
        System.arraycopy(salt, 0, nonce, 0, 4)
        val ssrc = header.ssrc
        val seq = header.sequence
        if (ssrc < 0 || ssrc > 0xFFFF_FFFFL) throw MediaCryptoException("invalid ssrc")
        if (seq < 0 || seq > 0xFFFF_FFFFL) throw MediaCryptoException("invalid sequence")
        nonce[4] = (ssrc ushr 24 and 0xFFL).toByte()
        nonce[5] = (ssrc ushr 16 and 0xFFL).toByte()
        nonce[6] = (ssrc ushr 8 and 0xFFL).toByte()
        nonce[7] = (ssrc and 0xFFL).toByte()
        nonce[8] = (seq ushr 24 and 0xFFL).toByte()
        nonce[9] = (seq ushr 16 and 0xFFL).toByte()
        nonce[10] = (seq ushr 8 and 0xFFL).toByte()
        nonce[11] = (seq and 0xFFL).toByte()
        return nonce
    }

    companion object {
        private val HEX_KEY = "^[0-9a-f]{64}$".toRegex()
        private val HEX_SALT = "^[0-9a-f]{8}$".toRegex()
        private val random = SecureRandom()

        fun generateKeyHex(): String = bytesToHex(ByteArray(32).also { random.nextBytes(it) })
        fun generateSaltHex(): String = bytesToHex(ByteArray(4).also { random.nextBytes(it) })
        fun generateSsrc(): Long = (random.nextInt().toLong() and 0xFFFF_FFFFL).let { if (it == 0L) 1L else it }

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
}

data class OpenedDatagram(val header: MediaHeader, val payload: ByteArray)
