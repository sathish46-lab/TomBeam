package com.mirroring.android.screen.session

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.os.Bundle
import android.util.Log
import com.mirroring.android.network.ClipboardChunk
import com.mirroring.android.network.ClipboardFormat
import com.mirroring.android.network.ClipboardSync
import java.util.UUID
import kotlin.text.toByteArray

/// Transparent activity launched from the share sheet. Reads the clip (or the
/// shared text/image intent) and sends it to the Mac via the clipboard sync
/// protocol, then finishes.
class ClipboardSendActivity : Activity() {
    companion object {
        private const val TAG = "ClipboardSendActivity"
        private const val maxInlineBytes = 262_144L
        private const val chunkSize = 65_536L
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        sendClip()
        finish()
    }

    private fun sendClip() {
        val clip: ClipData? = try {
            intent.clipData
        } catch (e: Exception) {
            null
        }
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        val html = intent.getStringExtra(Intent.EXTRA_HTML_TEXT)

        val formats = mutableListOf<ClipboardFormat>()
        var primaryData: ByteArray? = null
        var primaryMime = "text/plain"

        if (clip != null && clip.itemCount > 0) {
            val item = clip.getItemAt(0)
            val itemText = item.text
            val itemHtml = item.htmlText
            val itemUri = item.uri
            if (itemText != null) {
                val data = itemText.toString().toByteArray(Charsets.UTF_8)
                primaryData = data
                primaryMime = "text/plain"
                formats.add(ClipboardFormat("text/plain", data.size, sha256Hex(data), data))
            }
            if (itemHtml != null) {
                val data = itemHtml.toString().toByteArray(Charsets.UTF_8)
                formats.add(ClipboardFormat("text/html", data.size, sha256Hex(data), data))
            }
            if (itemUri != null) {
                uriData(itemUri)?.let { data ->
                    formats.add(ClipboardFormat("image/png", data.size, sha256Hex(data), data))
                    if (primaryData == null) {
                        primaryData = data
                        primaryMime = "image/png"
                    }
                }
            }
        } else if (text != null) {
            val data = text.toString().toByteArray(Charsets.UTF_8)
            primaryData = data
            formats.add(ClipboardFormat("text/plain", data.size, sha256Hex(data), data))
        }

        if (formats.isEmpty() || primaryData == null) {
            Log.w(TAG, "No clipboard content to send")
            return
        }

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
        Log.i(TAG, "Share-sheet clipboard sent clip_id=$clipId origin=$origin chunks=${chunks.size}")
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
                        deviceId = "",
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
            deviceId = "",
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
            contentResolver.openInputStream(uri)?.use { input ->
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
