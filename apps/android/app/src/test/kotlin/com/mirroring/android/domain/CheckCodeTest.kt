package com.mirroring.android.domain

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class CheckCodeTest {

    private val fingerprint = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"

    @Test
    fun checkCodeFixedVector() {
        val token = "AbCdEf1234567890AbCdEf1234567890AbCdEf1234567890AbCdEf12"
        assertEquals("547-816-008", CheckCode.make(token, fingerprint))
    }

    @Test
    fun checkCodeZeroPadded() {
        // 68044562 -> zero-padded to 068044562 -> grouped 068-044-562
        assertEquals("068-044-562", CheckCode.make("tok-44", fingerprint))
    }

    @Test
    fun checkCodeGrouping() {
        assertEquals("261-644-649", CheckCode.make("vec-0", fingerprint))
        assertEquals("500-556-823", CheckCode.make("vec-1", fingerprint))
    }

    @Test
    fun checkCodeIsNineDigitsGroupedThreeThreeThree() {
        val code = CheckCode.make("any-token", fingerprint)
        val parts = code.split("-")
        assertEquals(3, parts.size)
        assertTrue(parts.all { it.length == 3 })
        assertTrue(code.all { it.isDigit() || it == '-' })
    }

    @Test
    fun checkCodeDeterministic() {
        val token = "deterministic-token"
        assertEquals(CheckCode.make(token, fingerprint), CheckCode.make(token, fingerprint))
    }

    @Test
    fun formatGroupsNineDigits() {
        assertEquals("189-332-574", CheckCode.format("189332574"))
        assertEquals("189-332-574", CheckCode.format("189-332-574"))
    }

    @Test
    fun formatLeavesNonNineDigitInputAlone() {
        assertEquals("12345", CheckCode.format("12345"))
    }
}
