package com.mirroring.android.screen.session

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.util.Base64
import android.util.Log
import androidx.core.content.FileProvider
import com.mirroring.android.domain.PairingStore
import com.mirroring.android.network.ClipboardChunk
import com.mirroring.android.network.ClipboardFormat
import com.mirroring.android.network.ClipboardSync
import com.mirroring.android.network.PinnedTlsClient
import com.mirroring.android.network.ProtocolParser
import java.util.Collections
import java.util.HashMap
import java.util.HashSet
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.text.toByteArray

/// Reads the clipboard when the app gains focus and sends it to the Mac.
/// Maintains its own pinned-TLS WebSocket connection to the Mac's signaling
/// port, so clipboard sync works without an active screen-sharing session.
class ClipboardSender(private val context: Context) {
    companion object {
        private const val TAG = "ClipboardSender"
        private const val maxInlineBytes = 262_144L // 256 KB
        private const val chunkSize = 65_536L // 64 KB
    }

    private val store = PairingStore(context = context)
    private val prefs = context.getSharedPreferences("com.mirroring.android.prefs", Context.MODE_PRIVATE)
    private val KEY_CLIPBOARD_ENABLED = "clipboard_enabled"
    private var tlsClient: PinnedTlsClient? = null
    private var connectThread: Thread? = null

    /// Clipboard receive state (standalone, no ShareSession needed).
    private val seenClipIds = Collections.synchronizedSet(HashSet<String>())
    private var lastRemoteClipHash: String? = null
    private val clipboardTransfers = Collections.synchronizedMap(HashMap<String, ClipboardTransferState>())

    /// True when the user has enabled clipboard sync in Settings.
    val isEnabled: Boolean
        get() = prefs.getBoolean(KEY_CLIPBOARD_ENABLED, false)

    /// Call from Activity.onWindowFocusChanged when hasFocus == true.
    fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus || !isEnabled) return
        ensureConnected()
        sendCurrentClip()
    }

    /// Ensure a standalone TLS connection to the Mac's signaling port exists.
    /// Blocks briefly (max 5 s) for the handshake to complete.
    private fun ensureConnected() {
        if (tlsClient != null) return
        val device = store.pairedDevicesSnapshot.values.firstOrNull()
            ?: return
        if (device.host.isEmpty() || device.port == 0) {
            Log.w(TAG, "No Mac host/port stored for clipboard; pair again")
            return
        }
        val fingerprint = device.fingerprint
        Log.i(TAG, "ClipboardSender: connecting to ${device.host}:${device.port}")
        tlsClient = PinnedTlsClient.createWithClientCert(
            fingerprint.takeIf { it.isNotEmpty() },
            com.mirroring.android.domain.CertificateStore.keyManagers(),
        )
        tlsClient!!.setReceiveCallback { text ->
            handleIncomingClipboard(text)
        }
        tlsClient!!.setClosedCallback {
            Log.w(TAG, "ClipboardSender: TLS connection closed")
            tlsClient = null
        }
        val connected = CountDownLatch(1)
        connectThread = Thread({
            try {
                tlsClient!!.connect(device.host, device.port)
                tlsClient!!.startReceiving()
                Log.i(TAG, "ClipboardSender: connected to ${device.host}:${device.port}")
            } catch (e: Exception) {
                Log.e(TAG, "ClipboardSender: connect failed: ${e.javaClass.simpleName}: ${e.message}")
                tlsClient = null
            } finally {
                connected.countDown()
            }
        }, "ClipboardTlsConnect")
        connectThread!!.isDaemon = true
        connectThread!!.start()
        // Wait up to 5 s for the TLS handshake to complete before sending.
        if (!connected.await(5, TimeUnit.SECONDS)) {
            Log.w(TAG, "ClipboardSender: connect timeout")
            tlsClient?.close()
            tlsClient = null
        }
    }

    fun disconnect() {
        connectThread?.interrupt()
        connectThread = null
        tlsClient?.close()
        tlsClient = null
    }

    private fun handleIncomingClipboard(text: String) {
        try {
            when (val message = ProtocolParser.parseSessionMessage(text)) {
                is ClipboardSync -> onClipboardSync(message)
                is ClipboardChunk -> onClipboardChunk(message)
                else -> Unit
            }
        } catch (e: Exception) {
            Log.w(TAG, "ClipboardSender: failed to parse incoming: ${e.message}")
        }
    }

    private fun onClipboardSync(sync: ClipboardSync) {
        Log.i(TAG, "clipboard_sync received clip_id=${sync.clipId.substring(0, 8)} origin=${sync.origin} formats=${sync.formats.size}")
        if (seenClipIds.contains(sync.clipId)) return
        val primaryHash = sync.formats.firstOrNull()?.sha256
        if (primaryHash == lastRemoteClipHash) return

        val chunksNeeded = HashMap<Int, MutableMap<Int, ByteArray>>()
        val chunkHashes = HashMap<Int, MutableMap<Int, String>>()
        val formatSizes = HashMap<Int, Int>()
        val formatSha256 = HashMap<String, String>()
        for (i in sync.formats.indices) {
            val fmt = sync.formats[i]
            formatSizes[i] = fmt.size
            formatSha256[fmt.mime] = fmt.sha256
            if (fmt.data != null) {
                chunksNeeded[i] = HashMap()
                chunksNeeded[i]!!.put(0, fmt.data)
                chunkHashes[i] = HashMap()
                chunkHashes[i]!!.put(0, fmt.sha256)
            }
        }
        clipboardTransfers[sync.clipId] = ClipboardTransferState(
            clipId = sync.clipId,
            formats = sync.formats,
            total = sync.totalChunks,
            receivedChunks = chunksNeeded,
            chunkHashes = chunkHashes,
            formatSizes = formatSizes,
            formatSha256 = formatSha256,
        )
    }

    private fun onClipboardChunk(chunk: ClipboardChunk) {
        Log.d(TAG, "clipboard_chunk received clip_id=${chunk.clipId.substring(0, 8)} fmt=${chunk.formatIndex} idx=${chunk.index}/${chunk.total}")
        val transfer = clipboardTransfers[chunk.clipId] ?: return
        val computedHash = sha256Hex(chunk.data)
        if (computedHash != chunk.sha256) {
            Log.e(TAG, "clipboard_chunk hash mismatch clip_id=${chunk.clipId.substring(0, 8)}")
            clipboardTransfers.remove(chunk.clipId)
            return
        }
        val fmtChunks = transfer.receivedChunks[chunk.formatIndex] ?: HashMap()
        fmtChunks[chunk.index] = chunk.data
        transfer.receivedChunks[chunk.formatIndex] = fmtChunks
        val fmtHashes = transfer.chunkHashes[chunk.formatIndex] ?: HashMap()
        fmtHashes[chunk.index] = chunk.sha256
        transfer.chunkHashes[chunk.formatIndex] = fmtHashes

        var allComplete = true
        for (i in transfer.formats.indices) {
            if (transfer.formats[i].data == null) {
                val received = transfer.receivedChunks[i]
                if (received == null || received.size < transfer.total) {
                    allComplete = false
                    break
                }
            }
        }
        if (!allComplete) return

        val finalData = HashMap<Int, ByteArray>()
        for (i in transfer.formats.indices) {
            val fmt = transfer.formats[i]
            val data: ByteArray
            if (fmt.data != null) {
                data = fmt.data
            } else {
                val received = transfer.receivedChunks[i] ?: return
                val assembled = ByteArray(fmt.size)
                var pos = 0
                var complete = true
                var idx = 0
                while (idx < transfer.total && complete) {
                    val piece = received[idx]
                    if (piece == null) {
                        complete = false
                    } else {
                        System.arraycopy(piece, 0, assembled, pos, piece.size)
                        pos += piece.size
                    }
                    idx++
                }
                if (!complete) { allComplete = false; break }
                if (assembled.size != fmt.size) {
                    Log.e(TAG, "clipboard size mismatch clip_id=${chunk.clipId.substring(0, 8)}")
                    clipboardTransfers.remove(chunk.clipId)
                    return
                }
                val assembledHash = sha256Hex(assembled)
                if (assembledHash != fmt.sha256) {
                    Log.e(TAG, "clipboard full hash mismatch clip_id=${chunk.clipId.substring(0, 8)}")
                    clipboardTransfers.remove(chunk.clipId)
                    return
                }
                data = assembled
            }
            finalData[i] = data
        }
        if (!allComplete) return

        val primaryData = finalData[0]
        if (primaryData != null) {
            lastRemoteClipHash = sha256Hex(primaryData)
        }

        applyClipboardToSystem(transfer.formats, finalData)

        seenClipIds.add(chunk.clipId)
        clipboardTransfers.remove(chunk.clipId)
        Log.i(TAG, "clipboard applied clip_id=${chunk.clipId.substring(0, 8)}")
    }

    private fun applyClipboardToSystem(formats: List<ClipboardFormat>, data: Map<Int, ByteArray>) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val primaryMime = formats.firstOrNull()?.mime ?: "text/plain"
        val clipData = when (primaryMime) {
            "text/plain" -> {
                val text = data[0]?.let { String(it, Charsets.UTF_8) } ?: ""
                ClipData.newPlainText("mirroring", text)
            }
            "text/html" -> {
                val text = data[0]?.let { String(it, Charsets.UTF_8) } ?: ""
                val html = data[1]?.let { String(it, Charsets.UTF_8) } ?: text
                ClipData.newHtmlText("mirroring", text, html)
            }
            "image/png" -> {
                val pngData = data[0]
                if (pngData != null) {
                    val file = java.io.File(context.cacheDir, "mirroring_clip.png")
                    file.writeBytes(pngData)
                    val uri = androidx.core.content.FileProvider.getUriForFile(
                        context,
                        "${context.packageName}.fileprovider",
                        file
                    )
                    ClipData.newRawUri("mirroring", uri)
                } else {
                    ClipData.newPlainText("mirroring", "")
                }
            }
            else -> ClipData.newPlainText("mirroring", "")
        }
        cm.setPrimaryClip(clipData)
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

        // Send via standalone TLS connection (works with or without screen sharing).
        val sent = sendRaw(sync, chunks)
        if (sent) {
            Log.i(TAG, "Clipboard sent clip_id=$clipId origin=$origin chunks=${chunks.size}")
        } else {
            Log.w(TAG, "Clipboard not sent: no TLS connection to Mac")
        }
    }

    private fun sendRaw(sync: ClipboardSync, chunks: List<ClipboardChunk>): Boolean {
        val client = tlsClient ?: return false
        val payload = org.json.JSONObject()
            .put("type", sync.type)
            .put("version", sync.version)
            .put("device_id", sync.deviceId)
        if (sync.sessionId != null) payload.put("session_id", sync.sessionId)
        payload.put("clip_id", sync.clipId)
            .put("origin", sync.origin)
        val formatsArr = org.json.JSONArray()
        for (fmt in sync.formats) {
            val fmtObj = org.json.JSONObject()
                .put("mime", fmt.mime)
                .put("size", fmt.size)
                .put("sha256", fmt.sha256)
            if (fmt.data != null) fmtObj.put("data", Base64.encodeToString(fmt.data, Base64.NO_WRAP))
            formatsArr.put(fmtObj)
        }
        payload.put("formats", formatsArr)
        payload.put("total_chunks", sync.totalChunks)
        client.sendText(payload.toString())
        for (chunk in chunks) {
            val chunkPayload = org.json.JSONObject()
                .put("type", chunk.type)
                .put("version", chunk.version)
                .put("device_id", chunk.deviceId)
            if (chunk.sessionId != null) chunkPayload.put("session_id", chunk.sessionId)
            chunkPayload.put("clip_id", chunk.clipId)
                .put("format_index", chunk.formatIndex)
                .put("index", chunk.index)
                .put("total", chunk.total)
                .put("data", Base64.encodeToString(chunk.data, Base64.NO_WRAP))
                .put("sha256", chunk.sha256)
            client.sendText(chunkPayload.toString())
        }
        return true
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
