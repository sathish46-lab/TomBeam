package com.mirroring.android.domain

import java.security.MessageDigest
import java.util.Locale

/** Derives the 9-digit check code shown under the QR code on the Mac and on
 * the Android phone after a successful scan, so the two can confirm they
 * scanned the same code.
 *
 * Algorithm: SHA-256(token bytes || certificate fingerprint bytes), take the
 * first 8 bytes as a big-endian unsigned 64-bit integer, mod 1_000_000_000,
 * zero-padded to 9 digits, grouped 3-3-3.
 */
object CheckCode {
    fun make(token: String, fingerprint: String): String {
        val data = (token + fingerprint).toByteArray(Charsets.UTF_8)
        val hash = MessageDigest.getInstance("SHA-256").digest(data)
        var code: Long = 0
        for (i in 0 until 8) {
            val b = hash[i].toInt().and(0xFF)
            code = ((code shl 8) + b) % 1_000_000_000
        }
        val digits = String.format(Locale.ROOT, "%09d", code)
        return grouped(digits)
    }

    /** Formats nine raw digits (dashes ignored) as 3-3-3 for display. */
    fun format(raw: String): String {
        val digits = raw.filter { it.isDigit() }
        if (digits.length != 9) return raw
        return grouped(digits)
    }

    private fun grouped(digits: String): String {
        return "${digits.substring(0, 3)}-${digits.substring(3, 6)}-${digits.substring(6, 9)}"
    }
}
