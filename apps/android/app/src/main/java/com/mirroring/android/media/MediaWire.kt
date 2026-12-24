package com.mirroring.android.media

import java.nio.ByteBuffer
import java.nio.ByteOrder

object MediaWire {
    const val VERSION = 1
    const val HEADER_SIZE = 28
    const val TAG_SIZE = 16
    const val MAX_DATAGRAM_SIZE = 1200
    const val MAX_PAYLOAD_SIZE = MAX_DATAGRAM_SIZE - HEADER_SIZE - TAG_SIZE

    const val FLAG_KEYFRAME = 0x01
    const val FLAG_END_OF_FRAME = 0x02
    const val FLAG_CONFIG = 0x04

    const val CODEC_NONE = 0
    const val CODEC_H264 = 1
    const val CODEC_HEVC = 2
    const val CODEC_AAC_LC = 3

    const val TYPE_VIDEO = 1
    const val TYPE_AUDIO = 2
    const val TYPE_PING = 3
    const val TYPE_PONG = 4
    const val TYPE_KEYFRAME_REQUEST = 5

    fun isKnownType(type: Int): Boolean = type in TYPE_VIDEO..TYPE_KEYFRAME_REQUEST
}

data class MediaHeader(
    val version: Int = MediaWire.VERSION,
    val type: Int,
    val flags: Int,
    val codec: Int,
    val sequence: Long,
    val timestamp: Long,
    val ssrc: Long,
    val frameSequence: Long,
    val fragmentIndex: Int,
    val fragmentCount: Int,
    val payloadLength: Int,
) {
    fun encode(): ByteArray {
        val buffer = ByteBuffer.allocate(MediaWire.HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
        buffer.put(version.toByte())
        buffer.put(type.toByte())
        buffer.put(flags.toByte())
        buffer.put(codec.toByte())
        buffer.putInt(sequence.toUInt32().toInt())
        buffer.putInt(timestamp.toUInt32().toInt())
        buffer.putInt(ssrc.toUInt32().toInt())
        buffer.putInt(frameSequence.toUInt32().toInt())
        buffer.putShort(fragmentIndex.toUShort().toInt().toShort())
        buffer.putShort(fragmentCount.toUShort().toInt().toShort())
        buffer.putShort(payloadLength.toUShort().toInt().toShort())
        buffer.putShort(0)
        return buffer.array()
    }

    companion object {
        fun decode(bytes: ByteArray): MediaHeader {
            if (bytes.size < MediaWire.HEADER_SIZE) throw MediaWireException("truncated media header")
            val buffer = ByteBuffer.wrap(bytes, 0, MediaWire.HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
            val version = buffer.get().toInt() and 0xFF
            val type = buffer.get().toInt() and 0xFF
            val flags = buffer.get().toInt() and 0xFF
            val codec = buffer.get().toInt() and 0xFF
            val sequence = buffer.getInt().toLong() and 0xFFFF_FFFFL
            val timestamp = buffer.getInt().toLong() and 0xFFFF_FFFFL
            val ssrc = buffer.getInt().toLong() and 0xFFFF_FFFFL
            val frameSequence = buffer.getInt().toLong() and 0xFFFF_FFFFL
            val fragmentIndex = buffer.getShort().toInt() and 0xFFFF
            val fragmentCount = buffer.getShort().toInt() and 0xFFFF
            val payloadLength = buffer.getShort().toInt() and 0xFFFF
            buffer.getShort()
            if (version != MediaWire.VERSION) throw MediaWireException("unsupported wire version $version")
            if (!MediaWire.isKnownType(type)) throw MediaWireException("unknown media packet type $type")
            return MediaHeader(
                version = version,
                type = type,
                flags = flags,
                codec = codec,
                sequence = sequence,
                timestamp = timestamp,
                ssrc = ssrc,
                frameSequence = frameSequence,
                fragmentIndex = fragmentIndex,
                fragmentCount = fragmentCount,
                payloadLength = payloadLength,
            )
        }
    }
}

class MediaWireException(message: String) : Exception(message)

private fun Long.toUInt32(): Long {
    if (this < 0 || this > 0xFFFF_FFFFL) throw MediaWireException("value out of uint32 range: $this")
    return this
}
