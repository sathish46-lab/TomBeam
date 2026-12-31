package com.mirroring.android

import android.content.Context
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.max
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

enum class UpdateCheckFrequency(val key: String) {
    AT_LAUNCH("at_launch"),
    DAILY("daily"),
    WEEKLY("weekly"),
    MONTHLY("monthly"),
    SILENT("silent"),
    NEVER("never");

    companion object {
        fun fromKey(key: String?): UpdateCheckFrequency =
            entries.firstOrNull { it.key == key } ?: DAILY
    }
}

/// Checks GitHub Releases for a newer version of the app.
///
/// The check frequency is chosen by the user in Settings. Fails silently when offline.
object UpdateChecker {
    data class State(
        val latestVersion: String? = null,
        val isUpdateAvailable: Boolean = false,
        val isChecking: Boolean = false,
        val frequency: UpdateCheckFrequency = UpdateCheckFrequency.DAILY,
    )

    private const val REPO = "sathish46-lab/TomBeam"
    const val RELEASES_URL = "https://github.com/$REPO/releases/latest"
    private const val API_URL = "https://api.github.com/repos/$REPO/releases/latest"
    private const val DAY_MS = 24L * 60 * 60 * 1000

    private const val PREFS = "update_checker"
    private const val KEY_LAST_CHECK = "last_check"
    private const val KEY_LATEST_VERSION = "latest_version"
    private const val KEY_FREQUENCY = "frequency"

    private val processStartMs = System.currentTimeMillis()

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    fun init(context: Context) {
        val appContext = context.applicationContext
        val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val latest = prefs.getString(KEY_LATEST_VERSION, null)
        val frequency = UpdateCheckFrequency.fromKey(prefs.getString(KEY_FREQUENCY, null))
        _state.value = State(
            latestVersion = latest,
            isUpdateAvailable = isNewer(latest, currentVersion(appContext)),
            frequency = frequency,
        )
        if (shouldAutoCheck(prefs, frequency)) {
            checkForUpdates(appContext)
        }
    }

    fun setFrequency(context: Context, frequency: UpdateCheckFrequency) {
        val appContext = context.applicationContext
        val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs.edit().putString(KEY_FREQUENCY, frequency.key).apply()
        _state.value = _state.value.copy(frequency = frequency)
        if (shouldAutoCheck(prefs, frequency)) {
            checkForUpdates(appContext)
        }
    }

    /// Manually check for updates (user-triggered).
    fun checkForUpdates(context: Context) {
        val appContext = context.applicationContext
        if (_state.value.isChecking) return
        _state.value = _state.value.copy(isChecking = true)

        Thread {
            var latest: String? = null
            try {
                val url = URL(API_URL)
                val connection = url.openConnection() as HttpURLConnection
                connection.requestMethod = "GET"
                connection.setRequestProperty("User-Agent", "TomBeam/${currentVersion(appContext)}")
                connection.setRequestProperty("Accept", "application/vnd.github+json")
                connection.connectTimeout = 10_000
                connection.readTimeout = 10_000

                val responseCode = connection.responseCode
                if (responseCode == 200) {
                    val response = connection.inputStream.bufferedReader().use { it.readText() }
                    val tagName = parseTagName(response)
                    if (tagName != null) {
                        val trimmed = tagName.trim()
                        latest = if (trimmed.startsWith("v", ignoreCase = true)) trimmed.substring(1) else trimmed
                    }
                }
                connection.disconnect()
            } catch (_: Exception) {
                // Fail silently when offline or on any other error.
            } finally {
                val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                val editor = prefs.edit().putLong(KEY_LAST_CHECK, System.currentTimeMillis())
                if (!latest.isNullOrEmpty()) {
                    editor.putString(KEY_LATEST_VERSION, latest)
                }
                editor.apply()
                val version = latest?.takeIf { it.isNotEmpty() } ?: prefs.getString(KEY_LATEST_VERSION, null)
                _state.value = _state.value.copy(
                    latestVersion = version,
                    isUpdateAvailable = isNewer(version, currentVersion(appContext)),
                    isChecking = false,
                )
            }
        }.start()
    }

    private fun shouldAutoCheck(
        prefs: android.content.SharedPreferences,
        frequency: UpdateCheckFrequency,
        now: Long = System.currentTimeMillis(),
    ): Boolean {
        if (frequency == UpdateCheckFrequency.NEVER) return false
        val lastCheck = prefs.getLong(KEY_LAST_CHECK, 0L)
        return when (frequency) {
            UpdateCheckFrequency.AT_LAUNCH -> lastCheck == 0L || lastCheck < processStartMs
            UpdateCheckFrequency.DAILY, UpdateCheckFrequency.SILENT ->
                lastCheck == 0L || now - lastCheck >= DAY_MS
            UpdateCheckFrequency.WEEKLY ->
                lastCheck == 0L || now - lastCheck >= 7 * DAY_MS
            UpdateCheckFrequency.MONTHLY ->
                lastCheck == 0L || now - lastCheck >= 30 * DAY_MS
            UpdateCheckFrequency.NEVER -> false
        }
    }

    private fun isNewer(candidate: String?, current: String?): Boolean {
        if (candidate.isNullOrEmpty() || current.isNullOrEmpty()) return false
        return VersionComparator.isNewer(candidate, current)
    }

    private fun currentVersion(context: Context): String? =
        try {
            context.packageManager.getPackageInfo(context.packageName, 0).versionName
        } catch (_: Exception) {
            null
        }

    private fun parseTagName(json: String): String? {
        val key = "\"tag_name\""
        val index = json.indexOf(key)
        if (index < 0) return null
        val start = json.indexOf('"', index + key.length + 1) ?: return null
        val end = json.indexOf('"', start + 1) ?: return null
        return json.substring(start + 1, end)
    }
}

/// Compares semantic version strings numerically (e.g. "0.10.0" > "0.9.0").
/// Equal versions return false — an equal version is not an update.
object VersionComparator {
    fun isNewer(a: String, b: String): Boolean {
        val aParts = normalize(a).split(".").map { it.toIntOrNull() ?: 0 }
        val bParts = normalize(b).split(".").map { it.toIntOrNull() ?: 0 }
        val maxLen = max(aParts.size, bParts.size)
        for (i in 0 until maxLen) {
            val av = if (i < aParts.size) aParts[i] else 0
            val bv = if (i < bParts.size) bParts[i] else 0
            if (av > bv) return true
            if (av < bv) return false
        }
        return false
    }

    private fun normalize(value: String): String {
        val trimmed = value.trim()
        return if (trimmed.startsWith("v", ignoreCase = true)) trimmed.substring(1) else trimmed
    }
}
