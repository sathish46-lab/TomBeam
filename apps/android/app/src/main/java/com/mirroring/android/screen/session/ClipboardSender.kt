package com.mirroring.android.screen.session

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.Log
import androidx.core.content.FileProvider
import com.mirroring.android.discovery.NsdDiscovery
import com.mirroring.android.domain.CertificateStore
import com.mirroring.android.domain.PairedDevice
import com.mirroring.android.domain.PairingStore
import com.mirroring.android.network.ClipboardChunk
import com.mirroring.android.network.ClipboardFormat
import com.mirroring.android.network.ClipboardSync
import com.mirroring.android.network.PinnedTlsClient
import com.mirroring.android.network.ProtocolParser
import com.mirroring.android.usb.UsbTunnelManager
import java.util.Collections
import java.util.HashMap
import java.util.HashSet
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.text.toByteArray

/// Reads the clipboard when the app gains focus and sends it to the Mac.
/// Maintains a single long-lived pinned-TLS WebSocket connection to the Mac's
/// signaling port, so clipboard sync works without an active screen-sharing
/// session. Sending and receiving have separate, default-off settings.
class ClipboardSender(private val context: Context) {
    companion object {
        private const val TAG = "ClipboardSender"
        private const val KEY_SEND_ENABLED = "clipboard_send_enabled"
        private const val KEY_RECEIVE_ENABLED = "clipboard_receive_enabled"
    }

    private val prefs = context.getSharedPreferences("com.mirroring.android.prefs", Context.MODE_PRIVATE)

    /// Single long-lived serial executor for all TLS/network work. Never tied
    /// to an Activity lifecycle.
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "ClipboardTls").apply { isDaemon = true }
    }

    @Volatile private var tlsClient: PinnedTlsClient? = null
    @Volatile private var connected = false

    /// Clipboard receive state (standalone, no ShareSession needed).
    private val seenClipIds = Collections.synchronizedSet(HashSet<String>())
    @Volatile private var lastRemoteClipHash: String? = null
    private val clipboardTransfers = Collections.synchronizedMap(HashMap<String, ClipboardTransferState>())

    /// Clipboard payloads awaiting delivery after a reconnect. Keyed by clip_id.
    private val pendingClipboard = Collections.synchronizedMap(HashMap<String, Pair<ClipboardSync, List<ClipboardChunk>>>())

    /// Main-looper handler for posting UI-thread results (clipboard write, errors).
    private val mainHandler = Handler(Looper.getMainLooper())

    /// True when this phone may send clipboard changes to the Mac.
    val isSendEnabled: Boolean
        get() = prefs.getBoolean(KEY_SEND_ENABLED, false)

    /// True when this phone may apply clipboard changes from the Mac.
    val isReceiveEnabled: Boolean
        get() = prefs.getBoolean(KEY_RECEIVE_ENABLED, false)

    /// True when either direction is enabled, so the TLS connection is needed.
    val isEnabled: Boolean
        get() = isSendEnabled || isReceiveEnabled

    /// Call from Activity.onWindowFocusChanged when hasFocus == true.
    fun onWindowFocusChanged(hasFocus: Boolean) {
        Log.i(TAG, "onWindowFocusChanged: hasFocus=$hasFocus, send=$isSendEnabled, receive=$isReceiveEnabled")
        if (!hasFocus || !isEnabled) {
            return
        }
        executor.execute {
            ensureConnected()
            if (isSendEnabled) sendCurrentClip()
        }
    }

    /// Public method to trigger clipboard sync directly from MainActivity.onCreate.
    fun syncClipboard() {
        Log.i(TAG, "syncClipboard: send=$isSendEnabled, receive=$isReceiveEnabled")
        if (!isEnabled) {
            return
        }
        executor.execute {
            ensureConnected()
            if (isSendEnabled) sendCurrentClip()
        }
    }

    /// Ensure a standalone TLS connection to the Mac's signaling port exists.
    /// Runs on background executor. Reuses existing connection if open.
    private fun ensureConnected() {
        if (connected && tlsClient != null) return
        // Fresh store so a device paired in this process is visible immediately.
        val device = PairingStore(context = context).pairedDevicesSnapshot.values.firstOrNull()
            ?: return
        val candidates = mutableListOf<Pair<String, Int>>()
        val usbHost = UsbTunnelManager().signalingHost()
        if (usbHost.isNotEmpty()) {
            candidates.add(usbHost to UsbTunnelManager.TLS_SERVER_PORT)
        }
        if (device.host.isNotEmpty() && device.port > 0 && !UsbTunnelManager.isLoopback(device.host)) {
            candidates.add(device.host to device.port)
        }
        for ((host, port) in candidates) {
            if (attemptConnect(device, host, port)) return
        }
        // Stored host may be a USB loopback address or a stale Wi-Fi IP. Discover
        // the Mac on the current LAN and retry over Wi-Fi.
        val discovered = discoverMac(device.deviceId)
        if (discovered != null && !candidates.contains(discovered)) {
            if (attemptConnect(device, discovered.first, discovered.second)) return
        }
        mainHandler.post {
            Log.w(TAG, "Clipboard: cannot reach Mac for clipboard sync")
        }
    }

    private fun attemptConnect(device: PairedDevice, host: String, port: Int): Boolean {
        Log.i(TAG, "ClipboardSender: connecting to $host:$port")
        val client = PinnedTlsClient.createWithClientCert(
            device.fingerprint.takeIf { it.isNotEmpty() },
            CertificateStore.keyManagers(),
        )
        client.setReceiveCallback { text ->
            handleIncomingClipboard(text)
        }
        client.setClosedCallback {
            Log.w(TAG, "ClipboardSender: TLS connection closed")
            if (tlsClient === client) {
                connected = false
                tlsClient = null
            }
        }
        return try {
            client.connect(host, port)
            client.startReceiving()
            tlsClient = client
            connected = true
            Log.i(TAG, "ClipboardSender: connected to $host:$port")
            // Resend any clipboard payloads that were queued while disconnected.
            flushPending()
            true
        } catch (e: Exception) {
            Log.e(TAG, "ClipboardSender: connect failed host=$host port=$port: ${e.javaClass.simpleName}: ${e.message}")
            try { client.close() } catch (_: Exception) {}
            false
        }
    }

    private fun discoverMac(macDeviceId: String): Pair<String, Int>? {
        val discovery = NsdDiscovery(context.applicationContext)
        val latch = CountDownLatch(1)
        val found = AtomicReference<Pair<String, Int>?>(null)
        try {
            discovery.discover { service ->
                if (found.get() == null &&
                    service.macDeviceId?.equals(macDeviceId, ignoreCase = true) == true
                ) {
                    found.set(service.host to service.port)
                    latch.countDown()
                }
            }
            latch.await(3, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.w(TAG, "ClipboardSender: discovery failed: ${e.javaClass.simpleName}: ${e.message}")
        } finally {
            discovery.shutdown()
        }
        val target = found.get()
        if (target != null) {
            Log.i(TAG, "ClipboardSender: discovered Mac at ${target.first}:${target.second}")
        } else {
            Log.w(TAG, "ClipboardSender: Mac $macDeviceId not found on LAN")
        }
        return target
    }

    fun disconnect() {
        executor.execute {
            connected = false
            tlsClient?.close()
            tlsClient = null
        }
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
        if (!isReceiveEnabled) {
            Log.i(TAG, "clipboard_sync ignored: receive disabled")
            return
        }
        Log.i(TAG, "clipboard_sync received clip_id=${sync.clipId.substring(0, 8)} origin=${sync.origin} formats=${sync.formats.size} chunks=${sync.chunkCounts.sum()}")
        if (sync.chunkCounts.size != sync.formats.size) return
        if (seenClipIds.contains(sync.clipId)) return
        val primaryHash = sync.formats.firstOrNull()?.sha256
        if (primaryHash == lastRemoteClipHash) return

        val received = HashMap<Int, MutableMap<Int, ByteArray>>()
        for (i in sync.formats.indices) {
            val inline = sync.formats[i].data
            if (inline != null) {
                received[i] = hashMapOf(0 to inline)
            }
        }
        clipboardTransfers[sync.clipId] = ClipboardTransferState(
            clipId = sync.clipId,
            formats = sync.formats,
            chunkCounts = sync.chunkCounts,
            receivedChunks = received,
        )
        if (sync.chunkCounts.all { it == 0 }) {
            finalizeInlineClipboard(sync.clipId)
        }
    }

    private fun finalizeInlineClipboard(clipId: String) {
        val transfer = clipboardTransfers[clipId] ?: return
        val finalData = HashMap<Int, ByteArray>()
        for (i in transfer.formats.indices) {
            val inline = transfer.formats[i].data ?: return
            if (sha256Hex(inline) != transfer.formats[i].sha256) {
                Log.e(TAG, "clipboard inline hash mismatch clip_id=${clipId.substring(0, 8)}")
                clipboardTransfers.remove(clipId)
                return
            }
            finalData[i] = inline
        }
        val primaryData = finalData[0]
        if (primaryData != null) {
            lastRemoteClipHash = sha256Hex(primaryData)
        }
        applyClipboardToSystem(transfer.formats, finalData)
        seenClipIds.add(clipId)
        clipboardTransfers.remove(clipId)
        Log.i(TAG, "clipboard applied clip_id=${clipId.substring(0, 8)} formats=${transfer.formats.size}")
    }

    private fun onClipboardChunk(chunk: ClipboardChunk) {
        if (!isReceiveEnabled) return
        Log.d(TAG, "clipboard_chunk received clip_id=${chunk.clipId.substring(0, 8)} fmt=${chunk.formatIndex} idx=${chunk.index}/${chunk.total}")
        val transfer = clipboardTransfers[chunk.clipId] ?: return
        if (chunk.formatIndex !in transfer.formats.indices ||
            chunk.total != transfer.chunkCounts[chunk.formatIndex] ||
            chunk.index !in 0 until chunk.total ||
            transfer.formats[chunk.formatIndex].data != null
        ) {
            Log.e(TAG, "clipboard_chunk invalid metadata clip_id=${chunk.clipId.substring(0, 8)}")
            clipboardTransfers.remove(chunk.clipId)
            return
        }
        val computedHash = sha256Hex(chunk.data)
        if (computedHash != chunk.sha256) {
            Log.e(TAG, "clipboard_chunk hash mismatch clip_id=${chunk.clipId.substring(0, 8)}")
            clipboardTransfers.remove(chunk.clipId)
            return
        }
        val fmtChunks = transfer.receivedChunks[chunk.formatIndex] ?: HashMap()
        fmtChunks[chunk.index] = chunk.data
        transfer.receivedChunks[chunk.formatIndex] = fmtChunks

        var allComplete = true
        for (i in transfer.formats.indices) {
            if (transfer.formats[i].data == null) {
                val received = transfer.receivedChunks[i]
                if (received == null || received.size != transfer.chunkCounts[i]) {
                    allComplete = false
                    break
                }
            }
        }
        if (!allComplete) return

        val finalData = HashMap<Int, ByteArray>()
        for (i in transfer.formats.indices) {
            val fmt = transfer.formats[i]
            val inline = fmt.data
            val data: ByteArray
            if (inline != null) {
                if (sha256Hex(inline) != fmt.sha256) {
                    Log.e(TAG, "clipboard inline hash mismatch clip_id=${chunk.clipId.substring(0, 8)}")
                    clipboardTransfers.remove(chunk.clipId)
                    return
                }
                data = inline
            } else {
                val received = transfer.receivedChunks[i] ?: return
                val assembled = ByteArray(fmt.size)
                var pos = 0
                var complete = true
                for (idx in 0 until transfer.chunkCounts[i]) {
                    val piece = received[idx]
                    if (piece == null) {
                        complete = false
                        break
                    }
                    if (pos + piece.size > fmt.size) {
                        Log.e(TAG, "clipboard size mismatch clip_id=${chunk.clipId.substring(0, 8)}")
                        clipboardTransfers.remove(chunk.clipId)
                        return
                    }
                    System.arraycopy(piece, 0, assembled, pos, piece.size)
                    pos += piece.size
                }
                if (!complete) { allComplete = false; break }
                if (pos != fmt.size) {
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
        Log.i(TAG, "clipboard applied clip_id=${chunk.clipId.substring(0, 8)} formats=${transfer.formats.size}")
    }

    private fun applyClipboardToSystem(formats: List<ClipboardFormat>, data: Map<Int, ByteArray>) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val textIndex = formats.indexOfFirst { it.mime == "text/plain" }
        val htmlIndex = formats.indexOfFirst { it.mime == "text/html" }
        val imageIndex = formats.indexOfFirst { it.mime == "image/png" }
        val text = data[textIndex]?.toString(Charsets.UTF_8)
        val html = data[htmlIndex]?.toString(Charsets.UTF_8)
        val primaryMime = formats.firstOrNull()?.mime ?: "text/plain"
        val clipData = when (primaryMime) {
            "text/plain" -> ClipData.newPlainText("mirroring", text ?: "")
            "text/html" -> ClipData.newHtmlText("mirroring", text ?: html ?: "", html ?: "")
            "image/png" -> {
                val pngData = data[imageIndex]
                if (pngData != null) {
                    val file = java.io.File(context.cacheDir, "mirroring_clip.png")
                    file.writeBytes(pngData)
                    val uri = FileProvider.getUriForFile(
                        context,
                        "${context.packageName}.fileprovider",
                        file
                    )
                    val description = ClipDescription("mirroring", arrayOf("image/png"))
                    val item = ClipData.Item(uri)
                    ClipData(description, item)
                } else {
                    ClipData.newPlainText("mirroring", "")
                }
            }
            else -> ClipData.newPlainText("mirroring", "")
        }
        cm.setPrimaryClip(clipData)
    }

    /// Sends pre-built clipboard formats (e.g. from the share sheet) to the Mac.
    /// Runs on the background executor. Callers must ensure sensitivity was already checked.
    fun sendFormats(formats: List<ClipboardFormat>) {
        if (!isSendEnabled) {
            Log.w(TAG, "sendFormats: send disabled")
            return
        }
        if (formats.isEmpty()) return
        executor.execute {
            ensureConnected()
            if (connected) {
                val clipId = UUID.randomUUID().toString().lowercase()
                val origin = "android"
                val deviceId = CertificateStore.deviceFingerprintHex(context).take(32)
                val (sync, chunks) = ClipboardTransferBuilder.build(clipId, origin, deviceId, formats)
                val sent = sendRaw(sync, chunks)
                if (sent) {
                    Log.i(TAG, "ClipboardSender: sendFormats clip_id=$clipId formats=${sync.formats.size} chunks=${chunks.size}")
                } else {
                    Log.w(TAG, "ClipboardSender: sendFormats not sent: no TLS connection")
                }
            } else {
                Log.w(TAG, "ClipboardSender: no TLS connection to Mac for sendFormats")
            }
        }
    }

    private fun sendCurrentClip() {
        if (!isSendEnabled) return
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = cm.primaryClip
        if (clip == null || clip.itemCount == 0) {
            Log.i(TAG, "sendCurrentClip: no clipboard content")
            return
        }
        if (isSensitiveClip(clip)) {
            Log.i(TAG, "sendCurrentClip: skipping sensitive clipboard")
            return
        }

        val item = clip.getItemAt(0)
        val formats = mutableListOf<ClipboardFormat>()

        fun addFormat(mime: String, data: ByteArray): Boolean {
            return try {
                formats.add(ClipboardPayloadPolicy.format(mime, data))
                true
            } catch (e: IllegalArgumentException) {
                Log.w(TAG, "Clipboard item exceeds size cap: mime=$mime size=${data.size} limit=${ClipboardTransferLimits.capFor(mime)}")
                false
            }
        }

        val text = item.text
        if (text != null) {
            if (!addFormat("text/plain", text.toString().toByteArray(Charsets.UTF_8))) return
        }
        val html = item.htmlText
        if (html != null) {
            if (!addFormat("text/html", html.toString().toByteArray(Charsets.UTF_8))) return
        }
        val uri = item.uri
        if (uri != null) {
            val image = readPngUri(uri)
            if (image.oversized) return
            if (image.data != null) {
                if (!addFormat("image/png", image.data)) return
            }
        }

        if (formats.isEmpty()) {
            Log.i(TAG, "sendCurrentClip: no supported clipboard content")
            return
        }

        val clipId = UUID.randomUUID().toString().lowercase()
        val origin = "android"
        val deviceId = CertificateStore.deviceFingerprintHex(context).take(32)
        val (sync, chunks) = ClipboardTransferBuilder.build(clipId, origin, deviceId, formats)

        val sent = sendRaw(sync, chunks)
        if (sent) {
            Log.i(TAG, "Clipboard sent clip_id=$clipId origin=$origin formats=${sync.formats.size} chunks=${chunks.size}")
        } else {
            Log.w(TAG, "Clipboard not sent: no TLS connection to Mac")
        }
    }

    private fun isSensitiveClip(clip: ClipData): Boolean {
        val extras = clip.description.extras ?: return false
        return extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false)
    }

    private data class UriReadResult(val data: ByteArray?, val oversized: Boolean)

    private fun readPngUri(uri: android.net.Uri): UriReadResult {
        val mime = try {
            context.contentResolver.getType(uri)?.lowercase()
        } catch (e: Exception) {
            Log.w(TAG, "Failed to resolve URI MIME: ${e.javaClass.simpleName}")
            null
        }
        if (mime != "image/png") {
            Log.w(TAG, "Skipping clipboard URI with unsupported MIME=${mime ?: "unknown"}")
            return UriReadResult(null, false)
        }
        return try {
            context.contentResolver.openInputStream(uri)?.use { input ->
                val data = ClipboardPayloadPolicy.readLimited(input, ClipboardTransferLimits.maxImageBytes)
                when {
                    data.size > ClipboardTransferLimits.maxImageBytes -> {
                        Log.w(TAG, "Clipboard image exceeds size cap: limit=${ClipboardTransferLimits.maxImageBytes}")
                        UriReadResult(null, true)
                    }
                    data.isEmpty() -> {
                        Log.w(TAG, "Clipboard image is empty")
                        UriReadResult(null, false)
                    }
                    else -> UriReadResult(data, false)
                }
            } ?: UriReadResult(null, false)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read clipboard URI: ${e.javaClass.simpleName}")
            UriReadResult(null, false)
        }
    }

    private fun sendRaw(sync: ClipboardSync, chunks: List<ClipboardChunk>): Boolean {
        val client = tlsClient ?: return false
        // Queue for resend before attempting delivery.
        pendingClipboard[sync.clipId] = Pair(sync, chunks)
        try {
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
            payload.put("chunk_counts", org.json.JSONArray(sync.chunkCounts))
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
            pendingClipboard.remove(sync.clipId)
            return true
        } catch (e: Exception) {
            Log.w(TAG, "Clipboard send failed: ${e.javaClass.simpleName}: ${e.message}")
            connected = false
            tlsClient = null
            try { client.close() } catch (_: Exception) {}
            return false
        }
    }

    /// Resends all clipboard payloads queued while disconnected. Called after reconnect.
    private fun flushPending() {
        if (pendingClipboard.isEmpty()) return
        Log.i(TAG, "ClipboardSender: resending ${pendingClipboard.size} pending clipboard item(s)")
        val toSend = pendingClipboard.toMap()
        pendingClipboard.clear()
        for ((clipId, pair) in toSend) {
            val (sync, chunks) = pair
            Log.i(TAG, "ClipboardSender: resending clip_id=$clipId formats=${sync.formats.size} chunks=${chunks.size}")
            sendRaw(sync, chunks)
        }
    }

    private fun sha256Hex(data: ByteArray): String {
        return java.security.MessageDigest.getInstance("SHA-256").digest(data)
            .joinToString("") { "%02x".format(it) }
    }
}
