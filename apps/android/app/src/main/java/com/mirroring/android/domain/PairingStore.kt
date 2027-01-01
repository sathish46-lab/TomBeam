package com.mirroring.android.domain

import android.content.Context
import android.content.SharedPreferences
import com.mirroring.android.AppVariant
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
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
    val host: String = "",
    val port: Int = 0,
)

sealed class ConsumeOutcome {
    data class Accepted(val entry: TokenEntry) : ConsumeOutcome()
    data class Rejected(val reason: ConsumeReason, val nowLocked: Boolean) : ConsumeOutcome()
}

enum class ConsumeReason { Unknown, Expired, Reused, Locked }

class PairingStore(
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val context: Context? = null,
) {
    private val prefs: SharedPreferences? = context?.applicationContext?.getSharedPreferences(AppVariant.prefsPairing, Context.MODE_PRIVATE)

    private val tokens = mutableMapOf<String, TokenEntry>()
    private var pairedDevices = mutableMapOf<String, PairedDevice>()
    private var failureCount = 0
    private val lock = Any()

    init {
        loadPairedDevices()
    }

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

    fun addPairedDevice(
        deviceId: String,
        name: String,
        platform: String,
        fingerprint: String,
        host: String = "",
        port: Int = 0,
    ) {
        synchronized(lock) {
            if (platform == "macos") {
                val stale = pairedDevices.filterValues {
                    it.deviceId != deviceId && it.platform == platform && it.name == name
                }.keys
                pairedDevices.keys.removeAll(stale)
            }
            pairedDevices[deviceId] = PairedDevice(deviceId, name, platform, fingerprint, host, port)
        }
        savePairedDevices()
    }

    fun isPaired(deviceId: String, fingerprint: String): Boolean = synchronized(lock) {
        pairedDevices[deviceId]?.fingerprint == fingerprint
    }

    fun removePairedDevice(deviceId: String): Boolean = synchronized(lock) {
        val removed = pairedDevices.remove(deviceId) != null
        if (removed) savePairedDevices()
        removed
    }

    val pairedDevicesSnapshot: Map<String, PairedDevice>
        get() = synchronized(lock) { pairedDevices.toMap() }

    fun clearTokens() {
        synchronized(lock) { tokens.clear() }
    }

    // MARK: - SharedPreferences persistence for paired devices

    private fun savePairedDevices() {
        val editor = prefs?.edit() ?: return
        val array = JSONArray()
        for ((_, device) in pairedDevices) {
            val obj = JSONObject()
            obj.put("deviceId", device.deviceId)
            obj.put("name", device.name)
            obj.put("platform", device.platform)
            obj.put("fingerprint", device.fingerprint)
            obj.put("host", device.host)
            obj.put("port", device.port)
            array.put(obj)
        }
        editor.putString("paired_devices", array.toString())
        editor.apply()
    }

    private fun loadPairedDevices() {
        val json = prefs?.getString("paired_devices", null) ?: return
        try {
            val array = JSONArray(json)
            val map = mutableMapOf<String, PairedDevice>()
            for (i in 0 until array.length()) {
                val obj = array.getJSONObject(i)
                val deviceId = obj.getString("deviceId")
                val name = obj.getString("name")
                val platform = obj.getString("platform")
                val fingerprint = obj.getString("fingerprint")
                val host = obj.optString("host", "")
                val port = obj.optInt("port", 0)
                map[deviceId] = PairedDevice(deviceId, name, platform, fingerprint, host, port)
            }
            pairedDevices = map
        } catch (e: JSONException) {
            // Corrupted prefs; start fresh.
        }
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
