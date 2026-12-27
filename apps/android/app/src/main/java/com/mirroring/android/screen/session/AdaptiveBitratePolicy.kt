package com.mirroring.android.screen.session

object AdaptiveBitratePolicy {
    const val WIFI_WRITE_BLOCK_THRESHOLD_MS = 20
    const val USB_WRITE_BLOCK_THRESHOLD_MS = 20
    const val QUEUE_WAIT_THRESHOLD_MS = 10
    const val WIFI_RTT_THRESHOLD_MS = 120
    const val USB_RTT_THRESHOLD_MS = 50

    fun writeBlockThresholdMs(transport: String): Int =
        if (transport == "usb") USB_WRITE_BLOCK_THRESHOLD_MS else WIFI_WRITE_BLOCK_THRESHOLD_MS

    fun rttThresholdMs(transport: String): Int =
        if (transport == "usb") USB_RTT_THRESHOLD_MS else WIFI_RTT_THRESHOLD_MS

    fun congestionReasons(
        transport: String,
        writeBlockMs: Long,
        queueWaitMs: Long,
        rttMs: Int,
    ): List<String> {
        val reasons = ArrayList<String>(3)
        val writeThreshold = writeBlockThresholdMs(transport)
        if (writeBlockMs > writeThreshold) reasons.add("write_block_avg>${writeThreshold}ms")
        if (queueWaitMs > QUEUE_WAIT_THRESHOLD_MS) reasons.add("queue_wait_avg>${QUEUE_WAIT_THRESHOLD_MS}ms")
        val rttThreshold = rttThresholdMs(transport)
        if (rttMs > rttThreshold) reasons.add("rtt>${rttThreshold}ms")
        return reasons
    }
}
