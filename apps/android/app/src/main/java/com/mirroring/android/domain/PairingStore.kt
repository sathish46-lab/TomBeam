package com.mirroring.android.domain

import java.security.SecureRandom

data class TokenEntry(
    val expiresAt: Long,
    var used: Boolean = false,
    val macDeviceId: String? = null,
    val macFingerprint: String? = null,
)

data class PairedDevice(
    val deviceId: String,
    val name: String,
    val platform: String,
    val fingerprint: String,
)

sealed class ConsumeOutcome {
    data class Accepted(val entry: TokenEntry) : ConsumeOutcome()
    data class Rejected(val reason: ConsumeReason, val nowLocked: Boolean) : ConsumeOutcome()
}

enum class ConsumeReason { Unknown, Expired, Reused, Locked }

class PairingStore(private val clock: () -> Long = { System.currentTimeMillis() }) {
    private val tokens = mutableMapOf<String, TokenEntry>()
    private val pairedDevices = mutableMapOf<String, PairedDevice>()
    private var failureCount = 0
    private val lock = Any()

    fun generateToken(): String {
        val token = SecureToken.next()
        val expiresAt = clock() + 60_000
        synchronized(lock) {
            tokens[token] = TokenEntry(expiresAt)
            failureCount = 0
        }
        return token
    }

    fun consumeToken(token: String): ConsumeOutcome {
        synchronized(lock) {
            if (failureCount >= 5) {
                return ConsumeOutcome.Rejected(ConsumeReason.Locked, true)
            }
            val entry = tokens[token] ?: return reject(ConsumeReason.Unknown)
            if (entry.used) return reject(ConsumeReason.Reused)
            if (clock() > entry.expiresAt) return reject(ConsumeReason.Expired)
            entry.used = true
            return ConsumeOutcome.Accepted(entry)
        }
    }

    private fun reject(reason: ConsumeReason): ConsumeOutcome {
        failureCount++
        return ConsumeOutcome.Rejected(reason, failureCount >= 5)
    }

    fun isLocked(): Boolean = synchronized(lock) { failureCount >= 5 }

    fun failureCount(): Int = synchronized(lock) { failureCount }

    fun resetFailures() {
        synchronized(lock) { failureCount = 0 }
    }

    fun addPairedDevice(deviceId: String, name: String, platform: String, fingerprint: String) {
        synchronized(lock) {
            pairedDevices[deviceId] = PairedDevice(deviceId, name, platform, fingerprint)
        }
    }

    fun isPaired(deviceId: String, fingerprint: String): Boolean = synchronized(lock) {
        pairedDevices[deviceId]?.fingerprint == fingerprint
    }

    fun removePairedDevice(deviceId: String): Boolean = synchronized(lock) {
        pairedDevices.remove(deviceId) != null
    }

    val pairedDevicesSnapshot: Map<String, PairedDevice>
        get() = synchronized(lock) { pairedDevices.toMap() }

    fun clearTokens() {
        synchronized(lock) { tokens.clear() }
    }
}

private object SecureToken {
    private val random = SecureRandom()

    fun next(): String {
        val bytes = ByteArray(32)
        random.nextBytes(bytes)
        return java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }
}
