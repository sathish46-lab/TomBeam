package com.mirroring.android

import com.mirroring.android.domain.ConsumeOutcome
import com.mirroring.android.domain.ConsumeReason
import com.mirroring.android.domain.PairingStore
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

class PairingStoreTest {

    @Test
    fun generateAndConsumeTokenSucceeds() {
        val clock = buildClock(0L)
        val store = PairingStore(clock = { clock.value })
        val token = store.generateToken()
        assertEquals(0, store.failureCount())
        assertFalse(store.isLocked())

        val outcome = store.consumeToken(token)
        assertSame(ConsumeOutcome.Accepted::class.java, outcome::class.java)
        val accepted = outcome as ConsumeOutcome.Accepted
        assertTrue(accepted.entry.used)
    }

    @Test
    fun expiredTokenIsRejected() {
        val clock = buildClock(0L)
        val store = PairingStore(clock = { clock.value })
        val token = store.generateToken() // expires at 60_000

        clock.value = 120_000
        val outcome = store.consumeToken(token)
        assertTrue(outcome is ConsumeOutcome.Rejected)
        assertEquals(ConsumeReason.Expired, (outcome as ConsumeOutcome.Rejected).reason)
    }

    @Test
    fun reusedTokenIsRejected() {
        val clock = buildClock(0L)
        val store = PairingStore(clock = { clock.value })
        val token = store.generateToken()
        store.consumeToken(token)

        val outcome = store.consumeToken(token)
        assertTrue(outcome is ConsumeOutcome.Rejected)
        assertEquals(ConsumeReason.Reused, (outcome as ConsumeOutcome.Rejected).reason)
    }

    @Test
    fun unknownTokenIsRejected() {
        val store = PairingStore()
        val outcome = store.consumeToken("does-not-exist")
        assertTrue(outcome is ConsumeOutcome.Rejected)
        assertEquals(ConsumeReason.Unknown, (outcome as ConsumeOutcome.Rejected).reason)
    }

    @Test
    fun fiveFailuresLockOut() {
        val clock = buildClock(0L)
        val store = PairingStore(clock = { clock.value })
        val token = store.generateToken()

        repeat(5) {
            val outcome = store.consumeToken("bad-token")
            assertTrue(outcome is ConsumeOutcome.Rejected)
        }
        assertEquals(5, store.failureCount())
        assertTrue(store.isLocked())

        // valid token is rejected while locked
        val locked = store.consumeToken(token)
        assertTrue(locked is ConsumeOutcome.Rejected)
        assertEquals(ConsumeReason.Locked, (locked as ConsumeOutcome.Rejected).reason)

        // new token resets failures and clears lockout
        store.generateToken()
        assertEquals(0, store.failureCount())
        assertFalse(store.isLocked())
    }

    @Test
    fun resetFailuresClearsLockout() {
        val store = PairingStore()
        repeat(5) { store.consumeToken("bad") }
        assertTrue(store.isLocked())
        store.resetFailures()
        assertEquals(0, store.failureCount())
        assertFalse(store.isLocked())
    }

    @Test
    fun newTokenResetsFailures() {
        val store = PairingStore()
        repeat(4) { store.consumeToken("bad") }
        assertEquals(4, store.failureCount())
        store.generateToken()
        assertEquals(0, store.failureCount())
    }

    @Test
    fun addRemoveAndIsPaired() {
        val store = PairingStore()
        assertFalse(store.isPaired("dev-1", "fp-1"))

        store.addPairedDevice("dev-1", "Mac", "macos", "fp-1")
        assertTrue(store.isPaired("dev-1", "fp-1"))
        assertFalse(store.isPaired("dev-1", "wrong-fp"))
        assertFalse(store.isPaired("dev-2", "fp-1"))

        val snapshot = store.pairedDevicesSnapshot
        assertEquals(1, snapshot.size)
        assertEquals("Mac", snapshot["dev-1"]?.name)
        assertEquals("macos", snapshot["dev-1"]?.platform)

        assertTrue(store.removePairedDevice("dev-1"))
        assertFalse(store.isPaired("dev-1", "fp-1"))
        assertFalse(store.removePairedDevice("dev-1"))
    }

    @Test
    fun rePairingReplacesOldMacRecordWithoutDuplicates() {
        val store = PairingStore()
        store.addPairedDevice("mac-1", "Mac", "macos", "fp-old", "10.0.0.2", 8443)
        store.addPairedDevice("mac-2", "Mac", "macos", "fp-new", "10.0.0.2", 8443)

        val snapshot = store.pairedDevicesSnapshot
        assertEquals(1, snapshot.size)
        assertTrue(snapshot.containsKey("mac-2"))
        assertFalse(snapshot.containsKey("mac-1"))
        assertEquals("fp-new", snapshot["mac-2"]?.fingerprint)
    }

    @Test
    fun clearTokens() {
        val store = PairingStore()
        store.generateToken()
        store.clearTokens()
        assertTrue(store.consumeToken("any") is ConsumeOutcome.Rejected)
    }

    private class MutableTime(var value: Long)
    private fun buildClock(start: Long) = MutableTime(start)
}
