package com.mirroring.android.screen.session

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import com.mirroring.android.network.ClipboardChunk
import com.mirroring.android.network.ClipboardFormat
import com.mirroring.android.network.ClipboardSync
import java.util.UUID
import kotlin.text.toByteArray

/// Reads the clipboard when the app gains focus and sends it to the Mac.
/// Only sends when the user has explicitly enabled clipboard sync in settings.
class ClipboardSender(private val context: Context) {
    companion object {
        private const val TAG = "ClipboardSender"
        private const val PREFS_NAME = "com.mirroring.android.prefs"
        private const val KEY_CLIPBOARD_ENABLED = "clipboard_enabled"
        private const val maxInlineBytes = 262_144L // 256 KB
        private const val chunkSize = 65_536L // 64 KB
    }

    private val prefs: SharedPreferences = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    /// True when the user has enabled clipboard sync in Settings.
    val isEnabled: Boolean
        get() = prefs.getBoolean(KEY_CLIPBOARD_ENABLED, false)

    /// Call from Activity.onWindowFocusChanged when hasFocus == true.
    fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus || !isEnabled) return
        sendCurrentClip()
    }

    private fun sendCurrentClip() {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = cm.primaryClip
        if (clip == null || clip.itemCount == 0) return

        val item = clip.getItemAt(0)
        val text = item.text
        val html = item.htmlText
        val uri = item.uri

        val formats = mutableListOf<ClipboardFormat>()
        var primaryData: ByteArray? = null
        var primaryMime = "text/plain"

        if (text != null) {
            val data = text.toString().toByteArray(Charsets.UTF_8)
            primaryData = data
            primaryMime = "text/plain"
            formats.add(ClipboardFormat("text/plain", data.size, sha256Hex(data), data))
        }
        if (html != null) {
            val data = html.toString().toByteArray(Charsets.UTF_8)
            formats.add(ClipboardFormat("text/html", data.size, sha256Hex(data), data))
        }
        if (uri != null) {
            uriData(uri)?.let { data ->
                formats.add(ClipboardFormat("image/png", data.size, sha256Hex(data), data))
                if (primaryData == null) {
                    primaryData = data
                    primaryMime = "image/png"
                }
            }
        }

        if (formats.isEmpty() || primaryData == null) return

        // Size caps.
        for (fmt in formats) {
            val cap = if (fmt.mime == "image/png") 10_485_760L else 1_048_576L
            if (fmt.size > cap) {
                Log.w(TAG, "Clipboard item exceeds size cap: ${fmt.mime} ${fmt.size}")
                return
            }
        }

        val clipId = UUID.randomUUID().toString().lowercase()
        val origin = "android"
        val (sync, chunks) = buildTransfer(clipId, origin, formats, primaryData!!, primaryMime)

        ShareSession.sendClipboard(sync, chunks)
        Log.i(TAG, "Clipboard sent clip_id=$clipId origin=$origin chunks=${chunks.size}")
    }

    private fun buildTransfer(
        clipId: String,
        origin: String,
        formats: List<ClipboardFormat>,
        primaryData: ByteArray,
        primaryMime: String,
    ): Pair<ClipboardSync, List<ClipboardChunk>> {
        val syncFormats = mutableListOf<ClipboardFormat>()
        val chunks = mutableListOf<ClipboardChunk>()

        for ((i, fmt) in formats.withIndex()) {
            val needsChunks = (fmt.size > maxInlineBytes) || (fmt.mime == "image/png")
            if (needsChunks) {
                val data = fmt.data ?: continue
                val chunkList = chunkData(data)
                for ((idx, chunk) in chunkList.withIndex()) {
                    chunks.add(ClipboardChunk(
                        version = 3,
                        deviceId = "", // filled by ShareSession
                        sessionId = null,
                        clipId = clipId,
                        formatIndex = i,
                        index = idx,
                        total = chunkList.size,
                        data = chunk,
                        sha256 = sha256Hex(chunk),
                    ))
                }
                syncFormats.add(ClipboardFormat(fmt.mime, fmt.size, fmt.sha256, data = null))
            } else {
                syncFormats.add(fmt)
            }
        }

        val sync = ClipboardSync(
            version = 3,
            deviceId = "", // filled by ShareSession
            sessionId = null,
            clipId = clipId,
            origin = origin,
            formats = syncFormats,
            totalChunks = chunks.size,
        )
        return Pair(sync, chunks)
    }

    private fun uriData(uri: android.net.Uri): ByteArray? {
        return try {
            context.contentResolver.openInputStream(uri)?.use { input ->
                input.readBytes()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read URI $uri: ${e.message}")
            null
        }
    }

    private fun chunkData(data: ByteArray): List<ByteArray> {
        val chunks = mutableListOf<ByteArray>()
        var offset = 0
        while (offset < data.size) {
            val len = Math.min(chunkSize.toInt(), data.size - offset)
            chunks.add(data.copyOfRange(offset, offset + len))
            offset += len
        }
        return chunks
    }

    private fun sha256Hex(data: ByteArray): String {
        return java.security.MessageDigest.getInstance("SHA-256").digest(data)
            .joinToString("") { "%02x".format(it) }
    }
}
