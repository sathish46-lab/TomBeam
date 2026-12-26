package com.mirroring.android.media

import java.nio.ByteBuffer
import java.nio.ByteOrder

/// UDP media packet header (26 bytes).
///
/// Layout (all multibyte big-endian):
///   version u8, flags u8 (key=0x01, last=0x02), frame_id u32,
///   packet_index u16, packet_count u16, capture_time_us u64, counter u64
///
/// The header is transmitted in the clear and used as AAD for the
/// AES-128-GCM seal that follows it. The counter field doubles as the
/// GCM nonce suffix (4-byte direction salt + 8-byte counter).
data class UdpMediaHeader(
    val version: Int = 1,
    val flags: Int = 0,
    val frameId: Long,
    val packetIndex: Int,
    val packetCount: Int,
    val captureTimeUs: Long,
    val counter: Long,
) {
    fun encode(): ByteArray {
        val buffer = ByteBuffer.allocate(HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
        buffer.put(version.toByte())
        buffer.put(flags.toByte())
        buffer.putInt(frameId.toUInt32().toInt())
        buffer.putShort(packetIndex.toUShort().toInt().toShort())
        buffer.putShort(packetCount.toUShort().toInt().toShort())
        buffer.putLong(captureTimeUs)
        buffer.putLong(counter)
        return buffer.array()
    }

    companion object {
        const val HEADER_SIZE = 26
        const val FLAG_KEY = 0x01
        const val FLAG_LAST = 0x02

        fun decode(bytes: ByteArray): UdpMediaHeader {
            if (bytes.size < HEADER_SIZE) throw UdpMediaException("truncated udp header")
            val buffer = ByteBuffer.wrap(bytes, 0, HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
            val version = buffer.get().toInt() and 0xFF
            val flags = buffer.get().toInt() and 0xFF
            val frameId = buffer.getInt().toLong() and 0xFFFF_FFFFL
            val packetIndex = buffer.getShort().toInt() and 0xFFFF
            val packetCount = buffer.getShort().toInt() and 0xFFFF
            val captureTimeUs = buffer.getLong()
            val counter = buffer.getLong()
            if (version != 1) throw UdpMediaException("unsupported udp header version $version")
            return UdpMediaHeader(
                version = version,
                flags = flags,
                frameId = frameId,
                packetIndex = packetIndex,
                packetCount = packetCount,
                captureTimeUs = captureTimeUs,
                counter = counter,
            )
        }

        private fun Long.toUInt32(): Long {
            if (this < 0 || this > 0xFFFF_FFFFL) throw UdpMediaException("value out of uint32 range: $this")
            return this
        }

        private fun Int.toUShort(): Int {
            if (this < 0 || this > 0xFFFF) throw UdpMediaException("value out of uint16 range: $this")
            return this
        }
    }
}

class UdpMediaException(message: String) : Exception(message)
