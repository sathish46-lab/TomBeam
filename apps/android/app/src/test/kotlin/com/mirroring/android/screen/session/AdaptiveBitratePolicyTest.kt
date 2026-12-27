package com.mirroring.android.screen.session

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class AdaptiveBitratePolicyTest {

    @Test
    fun usbHealthySslWriteTimesAreNotCongestion() {
        val reasons = AdaptiveBitratePolicy.congestionReasons(
            transport = "usb",
            writeBlockMs = 8,
            queueWaitMs = 0,
            rttMs = 12,
        )
        assertTrue(reasons.isEmpty())
    }

    @Test
    fun usbStillDetectsGenuineWriteBlockCongestion() {
        val reasons = AdaptiveBitratePolicy.congestionReasons(
            transport = "usb",
            writeBlockMs = 21,
            queueWaitMs = 0,
            rttMs = 12,
        )
        assertEquals(listOf("write_block_avg>20ms"), reasons)
    }

    @Test
    fun wifiKeepsFiveMillisecondWriteBlockThreshold() {
        val reasons = AdaptiveBitratePolicy.congestionReasons(
            transport = "wifi",
            writeBlockMs = 6,
            queueWaitMs = 0,
            rttMs = 12,
        )
        assertEquals(listOf("write_block_avg>5ms"), reasons)
    }

    @Test
    fun queueWaitAndRttStillTriggerOnUsb() {
        val reasons = AdaptiveBitratePolicy.congestionReasons(
            transport = "usb",
            writeBlockMs = 4,
            queueWaitMs = 11,
            rttMs = 51,
        )
        assertEquals(listOf("queue_wait_avg>10ms", "rtt>50ms"), reasons)
    }
}
