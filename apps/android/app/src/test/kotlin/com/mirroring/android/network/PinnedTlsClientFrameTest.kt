package com.mirroring.android.network

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets

class PinnedTlsClientFrameTest {

    private fun buildUnmaskedTextFrame(text: String): ByteArray {
        val payload = text.toByteArray(StandardCharsets.UTF_8)
        val out = ByteArrayOutputStream()
        out.write(0x81) // FIN=1, opcode=1 (text)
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

    @Test
    fun `decodes 16-bit extended length text frame when low byte has high bit set`() {
        // 444 bytes = 0x01BC: low byte 0xBC has bit 7 set (negative as signed Byte)
        val payload = "a".repeat(444)
        val frame = buildUnmaskedTextFrame(payload)
        val client = PinnedTlsClient.create(null)

        val decoded = client.readWebSocketTextFrame(ByteArrayInputStream(frame))

        assertEquals(payload, decoded)
    }

    @Test
    fun `decodes 16-bit extended length text frame at 200 bytes`() {
        // 200 bytes = 0x00C8: low byte 0xC8 has bit 7 set
        val payload = "b".repeat(200)
        val frame = buildUnmaskedTextFrame(payload)
        val client = PinnedTlsClient.create(null)

        val decoded = client.readWebSocketTextFrame(ByteArrayInputStream(frame))

        assertEquals(payload, decoded)
    }
}
