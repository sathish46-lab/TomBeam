package com.mirroring.android.media

class ReplayWindow(private val windowSize: Int = 128) {
    private var initialized = false
    private var highest: Long = 0
    private val seen = BooleanArray(windowSize)

    @Synchronized
    fun accept(sequence: Long): Boolean {
        if (sequence < 0 || sequence > 0xFFFF_FFFFL) return false
        if (!initialized) {
            initialized = true
            highest = sequence
            seen.fill(false)
            seen[0] = true
            return true
        }
        if (sequence > highest) {
            val shiftLong = sequence - highest
            if (shiftLong >= windowSize.toLong()) {
                seen.fill(false)
            } else {
                val shift = shiftLong.toInt()
                var i = windowSize - 1
                while (i >= shift) {
                    seen[i] = seen[i - shift]
                    i--
                }
                for (j in 0 until shift) seen[j] = false
            }
            seen[0] = true
            highest = sequence
            return true
        }
        val offset = highest - sequence
        if (offset >= windowSize.toLong()) return false
        val index = offset.toInt()
        if (seen[index]) return false
        seen[index] = true
        return true
    }
}
