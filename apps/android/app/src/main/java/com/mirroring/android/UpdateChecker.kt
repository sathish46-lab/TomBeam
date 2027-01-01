package com.mirroring.android

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.mirroring.android.network.Json
import com.mirroring.android.network.JsonException
import com.mirroring.android.network.JsonParser
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.security.MessageDigest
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

data class UpdateAsset(
    val name: String,
    val downloadUrl: String,
    val sha256: String,
    val size: Long?,
)

data class UpdateRelease(
    val version: String,
    val releaseUrl: String,
    val apk: UpdateAsset?,
)

object UpdateReleaseParser {
    private const val APK_NAME = "Mirroring.apk"
    private val sha256Digest = Regex("^sha256:[0-9a-fA-F]{64}$", RegexOption.IGNORE_CASE)

    fun parse(json: String): UpdateRelease {
        val root = JsonParser.parse(json) as? Json.Obj
            ?: throw JsonException("release response must be an object")
        val tag = (root.map["tag_name"] as? Json.Str)?.s?.trim()
            ?: throw JsonException("missing tag_name")
        val version = tag.removePrefix("v").removePrefix("V").trim()
        if (version.isEmpty()) throw JsonException("invalid tag_name")
        val releaseUrl = httpsGitHubUrl((root.map["html_url"] as? Json.Str)?.s)
            ?: throw JsonException("invalid html_url")
        val assets = (root.map["assets"] as? Json.Arr)?.list.orEmpty()
            .mapNotNull { it as? Json.Obj }
        val apk = assets.firstOrNull { (it.map["name"] as? Json.Str)?.s == APK_NAME }
            ?.let { parseApkAsset(it) }
        return UpdateRelease(version = version, releaseUrl = releaseUrl, apk = apk)
    }

    private fun parseApkAsset(obj: Json.Obj): UpdateAsset? {
        val url = httpsGitHubUrl((obj.map["browser_download_url"] as? Json.Str)?.s) ?: return null
        val sha = parseSha256Digest((obj.map["digest"] as? Json.Str)?.s) ?: return null
        val size = (obj.map["size"] as? Json.Num)?.n
            ?.takeIf { it >= 0 && it == Math.floor(it) }
            ?.toLong()
        return UpdateAsset(name = APK_NAME, downloadUrl = url, sha256 = sha, size = size)
    }

    fun parseSha256Digest(digest: String?): String? {
        val value = digest?.trim() ?: return null
        if (!sha256Digest.matches(value)) return null
        return value.substringAfter(':').lowercase()
    }

    fun parseSha256(hex: String): ByteArray? {
        if (hex.length != 64) return null
        val bytes = ByteArray(32)
        for (i in 0 until 32) {
            val hi = Character.digit(hex[i * 2], 16)
            val lo = Character.digit(hex[i * 2 + 1], 16)
            if (hi < 0 || lo < 0) return null
            bytes[i] = ((hi shl 4) or lo).toByte()
        }
        return bytes
    }

    private fun httpsGitHubUrl(value: String?): String? {
        val raw = value?.trim() ?: return null
        val uri = try {
            URI(raw)
        } catch (_: Exception) {
            return null
        }
        if (!uri.scheme.equals("https", ignoreCase = true)) return null
        if (!uri.host.equals("github.com", ignoreCase = true)) return null
        return raw
    }
}

enum class UpdateCardPhase {
    CHECKING,
    UPDATE_AVAILABLE,
    UP_TO_DATE,
    ERROR,
    DOWNLOADING,
    VERIFYING,
    INSTALLING,
    PERMISSION_REQUIRED,
    INSTALLED,
}

enum class UpdateErrorKind {
    CHECK_FAILED,
    MISSING_ASSET,
    DOWNLOAD_FAILED,
    VERIFY_FAILED,
    INSTALL_FAILED,
}

data class UpdateCard(
    val phase: UpdateCardPhase,
    val currentVersion: String,
    val latestVersion: String? = null,
    val releaseUrl: String? = null,
    val progress: Float? = null,
    val error: UpdateErrorKind? = null,
)

/// Checks GitHub Releases for a newer version of the app and installs verified APKs.
object UpdateChecker {
    data class State(
        val latestVersion: String? = null,
        val isUpdateAvailable: Boolean = false,
        val isChecking: Boolean = false,
        val frequency: UpdateCheckFrequency = UpdateCheckFrequency.DAILY,
        val release: UpdateRelease? = null,
        val card: UpdateCard? = null,
    )

    private const val REPO = "sathish46-lab/TomBeam"
    const val RELEASES_URL = "https://github.com/$REPO/releases/latest"
    private const val API_URL = "https://api.github.com/repos/$REPO/releases/latest"
    private const val DAY_MS = 24L * 60 * 60 * 1000
    private const val DOWNLOAD_DIR = "updates"

    private val PREFS = AppVariant.prefsUpdates
    private const val KEY_LAST_CHECK = "last_check"
    private const val KEY_LATEST_VERSION = "latest_version"
    private const val KEY_FREQUENCY = "frequency"

    private val processStartMs = System.currentTimeMillis()

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    @Volatile private var appContext: Context? = null
    @Volatile private var busy = false
    @Volatile private var pendingApkPath: String? = null
    @Volatile private var activeRelease: UpdateRelease? = null

    fun init(context: Context) {
        if (AppVariant.isDev) return
        val appContext = context.applicationContext
        val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val latest = prefs.getString(KEY_LATEST_VERSION, null)
        val frequency = UpdateCheckFrequency.fromKey(prefs.getString(KEY_FREQUENCY, null))
        val current = currentVersion(appContext)

        if (this.appContext == null) {
            this.appContext = appContext
            _state.value = State(
                latestVersion = latest,
                isUpdateAvailable = isNewer(latest, current),
                frequency = frequency,
            )
            if (shouldAutoCheck(prefs, frequency)) {
                checkForUpdates(appContext, userInitiated = false)
            }
        } else {
            val state = _state.value
            _state.value = state.copy(
                latestVersion = state.latestVersion ?: latest,
                isUpdateAvailable = isNewer(state.latestVersion ?: latest, current),
                frequency = frequency,
            )
        }
    }

    fun setFrequency(context: Context, frequency: UpdateCheckFrequency) {
        if (AppVariant.isDev) return
        val appContext = context.applicationContext
        val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs.edit().putString(KEY_FREQUENCY, frequency.key).apply()
        _state.value = _state.value.copy(frequency = frequency)
        if (shouldAutoCheck(prefs, frequency)) {
            checkForUpdates(appContext, userInitiated = false)
        }
    }

    /// Manually check for updates (user-triggered) and show the update card.
    fun checkForUpdates(context: Context) {
        if (AppVariant.isDev) return
        checkForUpdates(context.applicationContext, userInitiated = true)
    }

    private fun checkForUpdates(appContext: Context, userInitiated: Boolean) {
        val state = _state.value
        if (state.isChecking || busy) return
        val current = currentVersion(appContext)
        if (userInitiated) {
            _state.value = state.copy(
                isChecking = true,
                card = UpdateCard(
                    phase = UpdateCardPhase.CHECKING,
                    currentVersion = current,
                    latestVersion = state.latestVersion,
                ),
            )
        } else {
            _state.value = state.copy(isChecking = true)
        }

        Thread {
            var release: UpdateRelease? = null
            var failed = false
            try {
                val url = URL(API_URL)
                val connection = url.openConnection() as HttpURLConnection
                connection.requestMethod = "GET"
                connection.setRequestProperty("User-Agent", "TomBeam/$current")
                connection.setRequestProperty("Accept", "application/vnd.github+json")
                connection.connectTimeout = 10_000
                connection.readTimeout = 10_000
                try {
                    if (connection.responseCode == 200) {
                        val response = connection.inputStream.bufferedReader().use { it.readText() }
                        release = UpdateReleaseParser.parse(response)
                    } else {
                        failed = true
                    }
                } finally {
                    connection.disconnect()
                }
            } catch (_: Exception) {
                failed = true
            }

            val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val editor = prefs.edit().putLong(KEY_LAST_CHECK, System.currentTimeMillis())
            if (release != null) {
                editor.putString(KEY_LATEST_VERSION, release.version)
            }
            editor.apply()

            val latest = release?.version ?: _state.value.latestVersion
            val newer = isNewer(latest, current)
            val nextCard: UpdateCard? = if (userInitiated) {
                when {
                    failed || release == null -> UpdateCard(
                        phase = UpdateCardPhase.ERROR,
                        currentVersion = current,
                        latestVersion = _state.value.latestVersion,
                        error = UpdateErrorKind.CHECK_FAILED,
                    )
                    newer -> UpdateCard(
                        phase = UpdateCardPhase.UPDATE_AVAILABLE,
                        currentVersion = current,
                        latestVersion = release.version,
                        releaseUrl = release.releaseUrl,
                    )
                    else -> UpdateCard(
                        phase = UpdateCardPhase.UP_TO_DATE,
                        currentVersion = current,
                        latestVersion = release.version,
                    )
                }
            } else {
                _state.value.card
            }
            activeRelease = if (release != null && newer) release else null
            _state.value = _state.value.copy(
                latestVersion = latest,
                isUpdateAvailable = newer,
                isChecking = false,
                release = if (release != null && newer) release else _state.value.release,
                card = nextCard,
            )
        }.start()
    }

    fun downloadAndInstall(context: Context) {
        if (AppVariant.isDev) return
        val appContext = context.applicationContext
        if (busy) return
        val state = _state.value
        val card = state.card ?: return
        if (card.phase != UpdateCardPhase.UPDATE_AVAILABLE) return
        val release = activeRelease ?: state.release
        val apk = release?.apk
        if (release == null || apk == null) {
            _state.value = state.copy(
                card = card.copy(
                    phase = UpdateCardPhase.ERROR,
                    error = UpdateErrorKind.MISSING_ASSET,
                ),
            )
            return
        }
        busy = true
        activeRelease = release
        _state.value = state.copy(
            card = card.copy(
                phase = UpdateCardPhase.DOWNLOADING,
                latestVersion = release.version,
                releaseUrl = release.releaseUrl,
                progress = 0f,
                error = null,
            ),
        )

        Thread {
            val dir = File(appContext.cacheDir, DOWNLOAD_DIR)
            if (!dir.exists() && !dir.mkdirs()) {
                fail(appContext, UpdateErrorKind.DOWNLOAD_FAILED)
                return@Thread
            }
            val file = File(dir, "Mirroring-${release.version}.apk")
            val downloaded = try {
                downloadApk(appContext, apk, file)
            } catch (_: Exception) {
                file.delete()
                fail(appContext, UpdateErrorKind.DOWNLOAD_FAILED)
                return@Thread
            }
            if (!downloaded || !verifyDigest(file, apk.sha256, apk.size)) {
                file.delete()
                fail(appContext, UpdateErrorKind.VERIFY_FAILED)
                return@Thread
            }
            pendingApkPath = file.absolutePath

            if (!canInstallPackages(appContext)) {
                val current = _state.value
                _state.value = current.copy(
                    card = current.card?.copy(
                        phase = UpdateCardPhase.PERMISSION_REQUIRED,
                        progress = null,
                        error = null,
                    ),
                )
                return@Thread
            }
            installApk(appContext, file)
        }.start()
    }

    private fun downloadApk(context: Context, asset: UpdateAsset, file: File): Boolean {
        val connection = URL(asset.downloadUrl).openConnection() as HttpURLConnection
        connection.requestMethod = "GET"
        connection.instanceFollowRedirects = true
        connection.setRequestProperty("User-Agent", "TomBeam/${currentVersion(context)}")
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        try {
            if (connection.responseCode != 200) return false
            val total = connection.contentLengthLong.takeIf { it > 0 } ?: asset.size ?: -1L
            var lastProgress = -1f
            var received = 0L
            connection.inputStream.use { input ->
                file.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        received += read
                        if (total > 0) {
                            val progress = (received.toFloat() / total.toFloat()).coerceIn(0f, 1f)
                            if (progress - lastProgress >= 0.01f || received >= total) {
                                lastProgress = progress
                                val current = _state.value
                                _state.value = current.copy(
                                    card = current.card?.copy(
                                        phase = UpdateCardPhase.DOWNLOADING,
                                        progress = progress,
                                    ),
                                )
                            }
                        }
                    }
                }
            }
            return total <= 0 || received == total
        } finally {
            connection.disconnect()
        }
    }

    private fun verifyDigest(file: File, expectedHex: String, expectedSize: Long?): Boolean {
        if (expectedSize != null && file.length() != expectedSize) return false
        val expected = UpdateReleaseParser.parseSha256(expectedHex) ?: return false
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return MessageDigest.isEqual(digest.digest(), expected)
    }

    private fun installApk(context: Context, file: File) {
        val current = _state.value
        _state.value = current.copy(
            card = current.card?.copy(
                phase = UpdateCardPhase.INSTALLING,
                progress = null,
                error = null,
            ),
        )
        try {
            val installer = context.packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setSize(file.length())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
            val sessionId = installer.createSession(params)
            installer.openSession(sessionId).use { session ->
                file.inputStream().use { input ->
                    session.openWrite("base.apk", 0, file.length()).use { output ->
                        input.copyTo(output)
                        session.fsync(output)
                    }
                }
                val statusIntent = Intent(context, UpdateInstallReceiver::class.java)
                    .setAction(UpdateInstallReceiver.ACTION_INSTALL_STATUS)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val pendingIntent = PendingIntent.getBroadcast(context, sessionId, statusIntent, flags)
                session.commit(pendingIntent.intentSender)
            }
            file.delete()
            pendingApkPath = null
        } catch (_: Exception) {
            file.delete()
            pendingApkPath = null
            fail(context, UpdateErrorKind.INSTALL_FAILED)
        }
    }

    fun openInstallPermissionSettings(context: Context) {
        if (AppVariant.isDev) return
        val appContext = context.applicationContext
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${appContext.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            appContext.startActivity(intent)
        } catch (_: Exception) {
            val current = _state.value
            _state.value = current.copy(
                card = current.card?.copy(
                    phase = UpdateCardPhase.ERROR,
                    error = UpdateErrorKind.INSTALL_FAILED,
                ),
            )
        }
    }

    fun onResume(context: Context) {
        if (AppVariant.isDev) return
        val appContext = context.applicationContext
        val path = pendingApkPath ?: return
        if (!busy) return
        val card = _state.value.card ?: return
        if (card.phase != UpdateCardPhase.PERMISSION_REQUIRED) return
        if (!canInstallPackages(appContext)) return
        val file = File(path)
        if (!file.exists()) {
            fail(appContext, UpdateErrorKind.INSTALL_FAILED)
            return
        }
        val current = _state.value
        _state.value = current.copy(
            card = current.card?.copy(
                phase = UpdateCardPhase.INSTALLING,
                progress = null,
                error = null,
            ),
        )
        Thread { installApk(appContext, file) }.start()
    }

    fun dismissCard() {
        val current = _state.value
        val card = current.card ?: return
        when (card.phase) {
            UpdateCardPhase.CHECKING, UpdateCardPhase.DOWNLOADING,
            UpdateCardPhase.VERIFYING, UpdateCardPhase.INSTALLING -> return
            UpdateCardPhase.UPDATE_AVAILABLE, UpdateCardPhase.UP_TO_DATE,
            UpdateCardPhase.ERROR, UpdateCardPhase.INSTALLED,
            UpdateCardPhase.PERMISSION_REQUIRED -> {
                pendingApkPath?.let { File(it).delete() }
                pendingApkPath = null
                busy = false
                _state.value = current.copy(card = null)
            }
        }
    }

    fun onInstallPendingUserAction() {
        val current = _state.value
        _state.value = current.copy(
            card = current.card?.copy(
                phase = UpdateCardPhase.INSTALLING,
                progress = null,
            ),
        )
    }

    fun onInstallSuccess(context: Context) {
        busy = false
        pendingApkPath = null
        val current = _state.value
        val installed = current.card?.latestVersion ?: current.latestVersion ?: currentVersion(context)
        _state.value = current.copy(
            latestVersion = installed,
            isUpdateAvailable = false,
            card = UpdateCard(
                phase = UpdateCardPhase.INSTALLED,
                currentVersion = installed,
                latestVersion = installed,
                releaseUrl = current.card?.releaseUrl,
            ),
        )
    }

    fun onInstallFailure(context: Context) {
        pendingApkPath?.let { File(it).delete() }
        pendingApkPath = null
        fail(context, UpdateErrorKind.INSTALL_FAILED)
    }

    private fun fail(context: Context, error: UpdateErrorKind) {
        busy = false
        val current = _state.value
        _state.value = current.copy(
            isChecking = false,
            card = current.card?.copy(
                phase = UpdateCardPhase.ERROR,
                progress = null,
                error = error,
            ),
        )
    }

    private fun canInstallPackages(context: Context): Boolean =
        context.packageManager.canRequestPackageInstalls()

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

    private fun currentVersion(context: Context): String =
        try {
            context.packageManager.getPackageInfo(context.packageName, 0).versionName
                ?: BuildConfig.VERSION_NAME
        } catch (_: Exception) {
            BuildConfig.VERSION_NAME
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
