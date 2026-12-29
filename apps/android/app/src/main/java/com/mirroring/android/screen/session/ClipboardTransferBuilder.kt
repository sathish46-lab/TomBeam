package com.mirroring.android.screen.session

import com.mirroring.android.network.ClipboardChunk
import com.mirroring.android.network.ClipboardFormat
import com.mirroring.android.network.ClipboardSync
import com.mirroring.android.network.ProtocolParser
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.security.MessageDigest

internal object ClipboardTransferLimits {
    const val maxTextBytes = 1_048_576
    const val maxImageBytes = 10_485_760
    const val inlineMaxBytes = 262_144
    const val chunkBytes = 65_536
    const val maxFormats = 3

    fun capFor(mime: String): Int = when (mime) {
        "image/png" -> maxImageBytes
        "text/plain", "text/html" -> maxTextBytes
        else -> throw IllegalArgumentException("unsupported clipboard MIME")
    }

    fun expectedChunkCount(size: Int): Int {
        if (size <= 0) return 0
        return (size + chunkBytes - 1) / chunkBytes
    }

    fun needsChunking(mime: String, size: Int): Boolean =
        mime == "image/png" || size > inlineMaxBytes
}

internal fun sha256Hex(data: ByteArray): String {
    return MessageDigest.getInstance("SHA-256").digest(data)
        .joinToString("") { "%02x".format(it) }
}

internal object ClipboardPayloadPolicy {
    /// Enforces the per-format cap before hashing.
    fun format(mime: String, data: ByteArray): ClipboardFormat {
        val cap = ClipboardTransferLimits.capFor(mime)
        require(data.size <= cap) { "clipboard payload exceeds cap for $mime" }
        return ClipboardFormat(mime = mime, size = data.size, sha256 = sha256Hex(data), data = data)
    }

    /// Reads at most maxBytes + 1 bytes so callers can detect oversized input
    /// without reading the rest of the stream.
    fun readLimited(input: InputStream, maxBytes: Int): ByteArray {
        require(maxBytes >= 0)
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        var remaining = maxBytes.toLong() + 1
        while (remaining > 0) {
            val read = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
            if (read == -1) break
            if (read == 0) continue
            out.write(buffer, 0, read)
            remaining -= read
        }
        return out.toByteArray()
    }
}

internal object ClipboardTransferBuilder {
    /// Builds a clipboard_sync header with per-format chunk counts and chunks
    /// ordered by format index then chunk index.
    fun build(
        clipId: String,
        origin: String,
        deviceId: String,
        formats: List<ClipboardFormat>,
        sessionId: String? = null,
    ): Pair<ClipboardSync, List<ClipboardChunk>> {
        require(formats.isNotEmpty() && formats.size <= ClipboardTransferLimits.maxFormats)
        val mimes = formats.map { it.mime }
        require(mimes.distinct().size == mimes.size) { "duplicate clipboard MIME" }

        val syncFormats = mutableListOf<ClipboardFormat>()
        val chunkCounts = mutableListOf<Int>()
        val chunks = mutableListOf<ClipboardChunk>()

        for ((formatIndex, fmt) in formats.withIndex()) {
            val data = fmt.data ?: throw IllegalArgumentException("missing clipboard payload")
            require(data.size == fmt.size) { "clipboard payload size mismatch" }
            require(data.size <= ClipboardTransferLimits.capFor(fmt.mime)) {
                "clipboard payload exceeds cap for ${fmt.mime}"
            }
            if (ClipboardTransferLimits.needsChunking(fmt.mime, fmt.size)) {
                val chunkList = chunkData(data, ClipboardTransferLimits.chunkBytes)
                require(chunkList.isNotEmpty())
                for ((index, chunk) in chunkList.withIndex()) {
                    chunks.add(ClipboardChunk(
                        version = ProtocolParser.VERSION,
                        deviceId = deviceId,
                        sessionId = sessionId,
                        clipId = clipId,
                        formatIndex = formatIndex,
                        index = index,
                        total = chunkList.size,
                        data = chunk,
                        sha256 = sha256Hex(chunk),
                    ))
                }
                chunkCounts.add(chunkList.size)
                syncFormats.add(ClipboardFormat(fmt.mime, fmt.size, fmt.sha256, data = null))
            } else {
                chunkCounts.add(0)
                syncFormats.add(fmt)
            }
        }

        val sync = ClipboardSync(
            version = ProtocolParser.VERSION,
            deviceId = deviceId,
            sessionId = sessionId,
            clipId = clipId,
            origin = origin,
            formats = syncFormats,
            chunkCounts = chunkCounts,
        )
        return Pair(sync, chunks)
    }

    private fun chunkData(data: ByteArray, chunkSize: Int): List<ByteArray> {
        val chunks = mutableListOf<ByteArray>()
        var offset = 0
        while (offset < data.size) {
            val length = minOf(chunkSize, data.size - offset)
            chunks.add(data.copyOfRange(offset, offset + length))
            offset += length
        }
        return chunks
    }
}
