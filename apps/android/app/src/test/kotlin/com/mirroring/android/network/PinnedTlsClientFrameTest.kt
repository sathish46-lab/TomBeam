package com.mirroring.android.network

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets

class PinnedTlsClientFrameTest {

    private fun buildUnmaskedFrame(opcode: Int, payload: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(0x80 or opcode) // FIN=1, opcode
        when {
            payload.size <= 125 -> out.write(payload.size)
            payload.size <= 65535 -> {
                out.write(126)
                out.write((payload.size ushr 8) and 0xFF)
                out.write(payload.size and 0xFF)
            }
            else -> error("payload too large for test")
        }
        out.write(payload)
        return out.toByteArray()
    }

    private fun buildUnmaskedTextFrame(text: String): ByteArray {
        return buildUnmaskedFrame(0x1, text.toByteArray(StandardCharsets.UTF_8))
    }

    private fun buildUnmaskedPingFrame(payload: ByteArray): ByteArray {
        return buildUnmaskedFrame(0x9, payload)
    }

    private fun buildUnmaskedPongFrame(payload: ByteArray): ByteArray {
        return buildUnmaskedFrame(0xA, payload)
    }

    private fun buildUnmaskedCloseFrame(): ByteArray {
        return buildUnmaskedFrame(0x8, ByteArray(0))
    }

    @Test
    fun `decodes 16-bit extended length text frame when low byte has high bit set`() {
        val payload = "a".repeat(444)
        val frame = buildUnmaskedTextFrame(payload)
        val client = PinnedTlsClient.create(null)

        val decoded = client.readWebSocketTextFrame(ByteArrayInputStream(frame))

        assertEquals(payload, decoded)
    }

    @Test
    fun `decodes 16-bit extended length text frame at 200 bytes`() {
        val payload = "b".repeat(200)
        val frame = buildUnmaskedTextFrame(payload)
        val client = PinnedTlsClient.create(null)

        val decoded = client.readWebSocketTextFrame(ByteArrayInputStream(frame))

        assertEquals(payload, decoded)
    }

    @Test
    fun `decodes ping frame with correct opcode`() {
        val payload = ByteArray(16) { it.toByte() }
        val frame = buildUnmaskedPingFrame(payload)
        val client = PinnedTlsClient.create(null)

        val decoded = client.readWebSocketFrame(ByteArrayInputStream(frame))

        assertNotNull(decoded)
        assertEquals(0x9, decoded!!.opcode)
        assertEquals(payload.contentToString(), decoded.payload.contentToString())
    }

    @Test
    fun `decodes pong frame with correct opcode`() {
        val payload = ByteArray(8) { (it * 2).toByte() }
        val frame = buildUnmaskedPongFrame(payload)
        val client = PinnedTlsClient.create(null)

        val decoded = client.readWebSocketFrame(ByteArrayInputStream(frame))

        assertNotNull(decoded)
        assertEquals(0xA, decoded!!.opcode)
        assertEquals(payload.contentToString(), decoded.payload.contentToString())
    }

    @Test
    fun `decodes close frame with correct opcode`() {
        val frame = buildUnmaskedCloseFrame()
        val client = PinnedTlsClient.create(null)

        val decoded = client.readWebSocketFrame(ByteArrayInputStream(frame))

        assertNotNull(decoded)
        assertEquals(0x8, decoded!!.opcode)
        assertEquals(0, decoded.payload.size)
    }

    @Test
    fun `masked encodeFrame round-trips through decoder`() {
        val payload = "hello clipboard".toByteArray(StandardCharsets.UTF_8)
        val maskKey = byteArrayOf(1, 2, 3, 4)
        val client = PinnedTlsClient.create(null)

        val frame = client.encodeFrame(payload, maskKey, 0x1)
        val decoded = client.readWebSocketFrame(ByteArrayInputStream(frame))

        assertEquals(0x80, frame[1].toInt() and 0x80)
        assertNotNull(decoded)
        assertEquals(0x1, decoded!!.opcode)
        assertEquals("hello clipboard", String(decoded.payload, StandardCharsets.UTF_8))
    }

    @Test
    fun `readWebSocketTextFrame rejects non-text opcode`() {
        val frame = buildUnmaskedPingFrame(ByteArray(4))
        val client = PinnedTlsClient.create(null)

        var thrown: Throwable? = null
        try {
            client.readWebSocketTextFrame(ByteArrayInputStream(frame))
        } catch (e: Throwable) {
            thrown = e
        }
        assertNotNull(thrown)
    }
}
