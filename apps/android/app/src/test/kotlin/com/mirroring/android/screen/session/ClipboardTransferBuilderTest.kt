package com.mirroring.android.screen.session

import com.mirroring.android.network.ClipboardFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream

class ClipboardTransferBuilderTest {
    private fun format(mime: String, data: ByteArray): ClipboardFormat =
        ClipboardPayloadPolicy.format(mime, data)

    @Test
    fun buildUsesPerFormatChunkCountsAndOrder() {
        val text = "inline".toByteArray()
        val html = ByteArray(ClipboardTransferLimits.inlineMaxBytes + 1) { 'h'.code.toByte() }
        val png = ByteArray(ClipboardTransferLimits.chunkBytes * 2 + 10) { 'p'.code.toByte() }
        val formats = listOf(
            format("text/plain", text),
            format("text/html", html),
            format("image/png", png),
        )
        val (sync, chunks) = ClipboardTransferBuilder.build(
            clipId = "01234567-89ab-cdef-0123-456789abcdef",
            origin = "android",
            deviceId = "phone-device-1",
            formats = formats,
            sessionId = "session-1234",
        )
        assertEquals(listOf(0, 5, 3), sync.chunkCounts)
        assertEquals(8, chunks.size)
        assertEquals(listOf(1, 1, 1, 1, 1, 2, 2, 2), chunks.map { it.formatIndex })
        assertEquals(listOf(5, 5, 5, 5, 5, 3, 3, 3), chunks.map { it.total })
        assertTrue(sync.formats[0].data!!.contentEquals(text))
        assertNull(sync.formats[1].data)
        assertNull(sync.formats[2].data)
        assertTrue(chunks.all { sha256Hex(it.data) == it.sha256 })
    }

    @Test
    fun buildRejectsDuplicateMimesAndOversizePayloads() {
        val data = "x".toByteArray()
        val duplicate = listOf(format("text/plain", data), format("text/plain", data))
        try {
            ClipboardTransferBuilder.build("id", "android", "device", duplicate)
            error("expected duplicate rejection")
        } catch (ignored: IllegalArgumentException) {
        }

        val huge = ByteArray(ClipboardTransferLimits.maxTextBytes + 1)
        try {
            format("text/plain", huge)
            error("expected cap rejection")
        } catch (ignored: IllegalArgumentException) {
        }
    }

    @Test
    fun readLimitedStopsAtCapPlusOne() {
        val input = ByteArrayInputStream(ByteArray(100) { 1 })
        val data = ClipboardPayloadPolicy.readLimited(input, 10)
        assertEquals(11, data.size)
    }
}
