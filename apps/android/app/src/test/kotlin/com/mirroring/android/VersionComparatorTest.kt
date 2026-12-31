package com.mirroring.android

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class VersionComparatorTest {
    @Test
    fun newerVersionIsRecognized() {
        assertTrue(VersionComparator.isNewer("0.10.0", "0.9.0"))
        assertTrue(VersionComparator.isNewer("1.2.3", "1.2.2"))
        assertTrue(VersionComparator.isNewer("2.0.0", "1.9.9"))
        assertTrue(VersionComparator.isNewer("v0.10.0", "0.9.0"))
    }

    @Test
    fun equalVersionIsNotAnUpdate() {
        assertFalse(VersionComparator.isNewer("0.3.0", "0.3.0"))
        assertFalse(VersionComparator.isNewer("1.0.0", "1.0.0"))
        assertFalse(VersionComparator.isNewer("v0.3.0", "0.3.0"))
    }

    @Test
    fun olderVersionIsNotAnUpdate() {
        assertFalse(VersionComparator.isNewer("0.9.0", "0.10.0"))
        assertFalse(VersionComparator.isNewer("1.2.2", "1.2.3"))
    }
}
