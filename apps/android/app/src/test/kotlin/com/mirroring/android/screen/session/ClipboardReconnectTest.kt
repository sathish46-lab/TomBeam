package com.mirroring.android.screen.session

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class ClipboardReconnectTest {

    @Test
    fun reconnectDelayStartsAtTwoSecondsAndDoubles() {
        assertEquals(CLIPBOARD_RECONNECT_BASE_MS, clipboardReconnectDelayMs(0))
        assertEquals(4_000L, clipboardReconnectDelayMs(1))
        assertEquals(8_000L, clipboardReconnectDelayMs(2))
        assertEquals(16_000L, clipboardReconnectDelayMs(3))
    }

    @Test
    fun reconnectDelayIsCappedAtThirtySeconds() {
        assertEquals(CLIPBOARD_RECONNECT_MAX_MS, clipboardReconnectDelayMs(4))
        assertEquals(CLIPBOARD_RECONNECT_MAX_MS, clipboardReconnectDelayMs(10))
    }

    @Test
    fun reconnectDelayHandlesNegativeAttempt() {
        assertEquals(CLIPBOARD_RECONNECT_BASE_MS, clipboardReconnectDelayMs(-1))
    }

    @Test
    fun everySendOutcomeMapsToADistinctMessage() {
        val messages = ClipboardSendOutcome.entries.map { it.messageRes() }
        assertEquals(ClipboardSendOutcome.entries.size, messages.distinct().size)
        assertTrue(messages.all { it != 0 })
    }
}
