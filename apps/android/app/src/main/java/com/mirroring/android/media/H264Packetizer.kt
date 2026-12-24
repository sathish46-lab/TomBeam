package com.mirroring.android.media

import java.io.ByteArrayOutputStream

object H264Nal {
    fun nalType(nal: ByteArray): Int = if (nal.isEmpty()) 0 else nal[0].toInt() and 0x1F

    fun splitAnnexB(data: ByteArray, offset: Int = 0, length: Int = data.size - offset): List<ByteArray> {
        val end = offset + length
        val starts = ArrayList<IntArray>() // [prefixStart, payloadStart]
        var i = offset
        while (i + 3 <= end) {
            if (data[i].toInt() == 0 && data[i + 1].toInt() == 0) {
                if (data[i + 2].toInt() == 1) {
                    starts.add(intArrayOf(i, i + 3))
                    i += 3
                    continue
                }
                if (i + 4 <= end && data[i + 2].toInt() == 0 && data[i + 3].toInt() == 1) {
                    starts.add(intArrayOf(i, i + 4))
                    i += 4
                    continue
                }
            }
            i++
        }
        val nals = ArrayList<ByteArray>(starts.size)
        for (index in starts.indices) {
            val payloadStart = starts[index][1]
            val nextPrefix = if (index + 1 < starts.size) starts[index + 1][0] else end
            if (nextPrefix > payloadStart) {
                val nal = data.copyOfRange(payloadStart, nextPrefix)
                if (nal.isNotEmpty()) nals.add(nal)
            }
        }
        return nals
    }
}

data class H264Fragment(
    val flags: Int,
    val fragmentIndex: Int,
    val fragmentCount: Int,
    val payload: ByteArray,
)

class H264Packetizer(private val maxPayloadSize: Int = MediaWire.MAX_PAYLOAD_SIZE) {

    fun packetize(nals: List<ByteArray>, keyframe: Boolean): List<H264Fragment> {
        if (maxPayloadSize < 8) throw MediaWireException("max payload too small")
        val cleaned = nals.filter { it.isNotEmpty() }
        if (cleaned.isEmpty()) return emptyList()

        val payloads = ArrayList<ByteArray>()
        val spsIndex = cleaned.indexOfFirst { H264Nal.nalType(it) == 7 }
        val ppsIndex = cleaned.indexOfFirst { H264Nal.nalType(it) == 8 }
        var includedStap = false

        if (spsIndex >= 0 && ppsIndex >= 0) {
            val stap = ByteArrayOutputStream()
            stap.write(0x78) // STAP-A, NRI=3
            var ok = true
            for (idx in listOf(spsIndex, ppsIndex)) {
                val nal = cleaned[idx]
                if (nal.size > 0xFFFF) { ok = false; break }
                stap.write((nal.size ushr 8) and 0xFF)
                stap.write(nal.size and 0xFF)
                stap.write(nal)
            }
            if (ok && stap.size() <= maxPayloadSize) {
                payloads.add(stap.toByteArray())
                includedStap = true
            }
        }

        for (index in cleaned.indices) {
            if (includedStap && (index == spsIndex || index == ppsIndex)) continue
            val nal = cleaned[index]
            if (nal.size <= maxPayloadSize) {
                payloads.add(nal.copyOf())
                continue
            }
            val maxChunk = maxPayloadSize - 2
            val indicator = ((nal[0].toInt() and 0xE0) or 28).toByte()
            val nalType = nal[0].toInt() and 0x1F
            var offset = 1
            var first = true
            while (offset < nal.size) {
                val chunk = minOf(maxChunk, nal.size - offset)
                val last = offset + chunk >= nal.size
                val payload = ByteArray(chunk + 2)
                payload[0] = indicator
                var fuHeader = nalType
                if (first) fuHeader = fuHeader or 0x80
                if (last) fuHeader = fuHeader or 0x40
                payload[1] = fuHeader.toByte()
                System.arraycopy(nal, offset, payload, 2, chunk)
                payloads.add(payload)
                offset += chunk
                first = false
            }
        }

        if (payloads.isEmpty()) return emptyList()
        if (payloads.size > 0xFFFF) throw MediaWireException("frame has too many fragments")
        val count = payloads.size
        return payloads.mapIndexed { index, payload ->
            var flags = 0
            if (keyframe) flags = flags or MediaWire.FLAG_KEYFRAME
            if (index == count - 1) flags = flags or MediaWire.FLAG_END_OF_FRAME
            H264Fragment(flags, index, count, payload)
        }
    }
}

data class VideoFrame(
    val timestamp: Long,
    val frameSequence: Long,
    val keyframe: Boolean,
    val nals: List<ByteArray>,
)

data class DepacketizeResult(
    val frame: VideoFrame? = null,
    val needsKeyframe: Boolean = false,
)

class H264Depacketizer {
    private var lastFrameSeq: Long = -1
    private var active = false
    private var completed = false
    private var currentTimestamp = 0L
    private var currentKeyframe = false
    private var currentCount = 0
    private var fragments: Array<ByteArray?> = emptyArray()
    private var received = 0
    private var sawEnd = false
    private var corrupted = false

    fun push(header: MediaHeader, payload: ByteArray): DepacketizeResult {
        if (header.type != MediaWire.TYPE_VIDEO) return DepacketizeResult()
        var needsKeyframe = false

        if (lastFrameSeq == -1L) {
            startFrame(header)
        } else if (header.frameSequence != lastFrameSeq) {
            if (active && !completed && (!frameIsComplete() || corrupted)) {
                needsKeyframe = true
            }
            if (!isNextFrame(lastFrameSeq, header.frameSequence)) {
                needsKeyframe = true
            }
            startFrame(header)
        } else if (!active) {
            // Duplicate fragment from an already completed or dropped frame.
            return DepacketizeResult()
        }

        if (header.fragmentCount <= 0 || header.fragmentIndex < 0 ||
            header.fragmentIndex >= header.fragmentCount || header.fragmentCount > 4096
        ) {
            corrupted = true
            return DepacketizeResult(needsKeyframe = true)
        }
        if (header.fragmentCount != currentCount) {
            corrupted = true
            return DepacketizeResult(needsKeyframe = true)
        }
        if (fragments[header.fragmentIndex] != null) return DepacketizeResult()
        fragments[header.fragmentIndex] = payload.copyOf()
        received++
        if (header.flags and MediaWire.FLAG_END_OF_FRAME != 0) sawEnd = true

        if (!frameIsComplete()) {
            return DepacketizeResult(needsKeyframe = needsKeyframe)
        }
        val assembled = assemble()
        if (assembled == null) {
            active = false
            corrupted = false
            return DepacketizeResult(needsKeyframe = true)
        }
        val frame = VideoFrame(
            timestamp = currentTimestamp,
            frameSequence = header.frameSequence,
            keyframe = currentKeyframe,
            nals = assembled,
        )
        active = false
        completed = true
        return DepacketizeResult(frame = frame, needsKeyframe = needsKeyframe)
    }

    private fun startFrame(header: MediaHeader) {
        lastFrameSeq = header.frameSequence
        active = true
        completed = false
        currentTimestamp = header.timestamp
        currentKeyframe = (header.flags and MediaWire.FLAG_KEYFRAME) != 0
        currentCount = header.fragmentCount
        fragments = if (currentCount in 1..4096) arrayOfNulls(currentCount) else emptyArray()
        received = 0
        sawEnd = false
        corrupted = false
    }

    private fun frameIsComplete(): Boolean =
        currentCount > 0 && received == currentCount && sawEnd && !corrupted && fragments.size == currentCount

    private fun isNextFrame(last: Long, next: Long): Boolean =
        ((last + 1) and 0xFFFF_FFFFL) == next

    private fun assemble(): List<ByteArray>? {
        if (corrupted || fragments.size != currentCount) return null
        val nals = ArrayList<ByteArray>()
        val fu = ByteArrayOutputStream()
        var inFu = false

        for (i in 0 until currentCount) {
            val payload = fragments[i] ?: return null
            if (payload.isEmpty()) return null
            val nalType = payload[0].toInt() and 0x1F
            when {
                nalType == 24 -> {
                    if (inFu) return null
                    var pos = 1
                    while (pos < payload.size) {
                        if (pos + 2 > payload.size) return null
                        val len = ((payload[pos].toInt() and 0xFF) shl 8) or
                            (payload[pos + 1].toInt() and 0xFF)
                        pos += 2
                        if (len <= 0 || pos + len > payload.size) return null
                        nals.add(payload.copyOfRange(pos, pos + len))
                        pos += len
                    }
                }
                nalType == 28 -> {
                    if (payload.size < 3) return null
                    val indicator = payload[0].toInt() and 0xFF
                    val fuHeader = payload[1].toInt() and 0xFF
                    val start = (fuHeader and 0x80) != 0
                    val end = (fuHeader and 0x40) != 0
                    val originalType = fuHeader and 0x1F
                    if (start) {
                        if (inFu) return null
                        inFu = true
                        fu.reset()
                        fu.write((indicator and 0xE0) or originalType)
                    } else if (!inFu) {
                        return null
                    }
                    fu.write(payload, 2, payload.size - 2)
                    if (end) {
                        nals.add(fu.toByteArray())
                        inFu = false
                        fu.reset()
                    }
                }
                nalType in 1..23 -> {
                    if (inFu) return null
                    nals.add(payload.copyOf())
                }
                else -> return null
            }
        }
        if (inFu || nals.isEmpty()) return null
        return nals
    }
}
