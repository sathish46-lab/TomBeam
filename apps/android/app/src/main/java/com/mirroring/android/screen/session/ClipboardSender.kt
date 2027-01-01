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
import com.mirroring.android.AppVariant
import com.mirroring.android.R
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
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/// Result of a user-visible clipboard send attempt.
enum class ClipboardSendOutcome {
    SENT,
    NOT_CONNECTED,
    NOTHING_TO_SEND,
    SEND_DISABLED,
    SENSITIVE_SKIPPED,
    UNSUPPORTED_OR_OVERSIZED,
}

fun ClipboardSendOutcome.messageRes(): Int = when (this) {
    ClipboardSendOutcome.SENT -> R.string.clipboard_toast_sent
    ClipboardSendOutcome.NOT_CONNECTED -> R.string.clipboard_toast_not_connected
    ClipboardSendOutcome.NOTHING_TO_SEND -> R.string.clipboard_toast_nothing
    ClipboardSendOutcome.SEND_DISABLED -> R.string.clipboard_toast_disabled
    ClipboardSendOutcome.SENSITIVE_SKIPPED -> R.string.clipboard_toast_sensitive_skipped
    ClipboardSendOutcome.UNSUPPORTED_OR_OVERSIZED -> R.string.clipboard_toast_unsupported
}

internal const val CLIPBOARD_RECONNECT_BASE_MS = 2_000L
internal const val CLIPBOARD_RECONNECT_MAX_MS = 30_000L

internal fun clipboardReconnectDelayMs(attempt: Int): Long {
    val shift = attempt.coerceAtLeast(0).coerceAtMost(4)
    return minOf(CLIPBOARD_RECONNECT_MAX_MS, CLIPBOARD_RECONNECT_BASE_MS shl shift)
}

/// App-scoped clipboard sync over a single long-lived pinned-TLS WebSocket to
/// the Mac's signaling port. It is owned by the process, started by
/// ClipboardSyncService while either clipboard switch is on, and reconnects
/// with bounded backoff. Sending and receiving are separate, default-off
/// settings. Clipboard contents are never logged.
class ClipboardSender private constructor(context: Context) {
    companion object {
        private const val TAG = "ClipboardSender"
        const val KEY_SEND_ENABLED = "clipboard_send_enabled"
        const val KEY_RECEIVE_ENABLED = "clipboard_receive_enabled"
        const val KEY_CURRENT_MAC = "clipboard_current_mac_id"
        private val PREFS = AppVariant.prefsMain

        @Volatile private var instance: ClipboardSender? = null

        fun get(context: Context): ClipboardSender {
            return instance ?: synchronized(this) {
                instance ?: ClipboardSender(context.applicationContext).also { instance = it }
            }
        }

        /// Remembers the Mac the user most recently paired with or shared to.
        fun setCurrentMac(context: Context, macDeviceId: String) {
            if (macDeviceId.isEmpty()) return
            val app = context.applicationContext
            app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_CURRENT_MAC, macDeviceId)
                .apply()
            get(app).onTargetChanged()
        }
    }

    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /// Single long-lived serial executor for all TLS/network work. Never tied
    /// to an Activity lifecycle.
    private val executor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "ClipboardTls").apply { isDaemon = true }
    }

    @Volatile private var tlsClient: PinnedTlsClient? = null
    @Volatile private var connected = false
    @Volatile private var connectedDeviceId: String? = null

    private var reconnectFuture: ScheduledFuture<*>? = null
    private var reconnectAttempt = 0

    /// Clipboard receive state (standalone, no ShareSession needed).
    private val seenClipIds = Collections.synchronizedSet(HashSet<String>())
    @Volatile private var lastRemoteClipHash: String? = null
    private val clipboardTransfers = Collections.synchronizedMap(HashMap<String, ClipboardTransferState>())

    /// Clipboard payloads awaiting delivery after a reconnect. Keyed by clip_id.
    private val pendingClipboard = Collections.synchronizedMap(HashMap<String, Pair<ClipboardSync, List<ClipboardChunk>>>())

    /// Main-looper handler for posting UI-thread results.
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

    /// Starts maintaining the connection. Called by ClipboardSyncService.
    fun start() {
        if (!isEnabled) return
        executor.execute {
            if (!isEnabled) return@execute
            if (connected && tlsClient != null) return@execute
            if (!ensureConnected()) {
                scheduleReconnect()
            }
        }
    }

    /// Stops maintaining the connection and drops any scheduled reconnect.
    fun stop() {
        executor.execute {
            cancelReconnect()
            disconnectInternal()
            reconnectAttempt = 0
        }
    }

    /// Call from Activity.onWindowFocusChanged when hasFocus == true.
    fun onWindowFocusChanged(hasFocus: Boolean) {
        Log.i(TAG, "onWindowFocusChanged: hasFocus=$hasFocus, send=$isSendEnabled, receive=$isReceiveEnabled")
        if (!hasFocus || !isEnabled) {
            return
        }
        executor.execute {
            if (!isEnabled) return@execute
            if (!ensureConnected()) {
                scheduleReconnect()
                return@execute
            }
            if (isSendEnabled) {
                sendCurrentClipInternal(null)
            }
        }
    }

    /// Explicitly sends the current clipboard. Safe to call from the UI while
    /// the app is in the foreground.
    fun sendCurrentClip(onResult: ((ClipboardSendOutcome) -> Unit)? = null) {
        if (!isSendEnabled) {
            postOutcome(onResult, ClipboardSendOutcome.SEND_DISABLED)
            return
        }
        executor.execute {
            if (!isSendEnabled) {
                postOutcome(onResult, ClipboardSendOutcome.SEND_DISABLED)
                return@execute
            }
            if (!ensureConnected()) {
                Log.w(TAG, "Clipboard not sent: not connected to Mac")
                scheduleReconnect()
                postOutcome(onResult, ClipboardSendOutcome.NOT_CONNECTED)
                return@execute
            }
            sendCurrentClipInternal(onResult)
        }
    }

    /// Sends pre-built clipboard formats (e.g. from the share sheet) to the Mac.
    /// Callers must ensure sensitivity was already checked.
    fun sendFormats(formats: List<ClipboardFormat>, onResult: ((ClipboardSendOutcome) -> Unit)? = null) {
        if (!isSendEnabled) {
            Log.w(TAG, "sendFormats: send disabled")
            postOutcome(onResult, ClipboardSendOutcome.SEND_DISABLED)
            return
        }
        if (formats.isEmpty()) {
            postOutcome(onResult, ClipboardSendOutcome.NOTHING_TO_SEND)
            return
        }
        executor.execute {
            if (!isSendEnabled) {
                postOutcome(onResult, ClipboardSendOutcome.SEND_DISABLED)
                return@execute
            }
            if (!ensureConnected()) {
                Log.w(TAG, "Clipboard not sent: not connected to Mac")
                scheduleReconnect()
                postOutcome(onResult, ClipboardSendOutcome.NOT_CONNECTED)
                return@execute
            }
            val clipId = UUID.randomUUID().toString().lowercase()
            val origin = "android"
            val deviceId = CertificateStore.deviceFingerprintHex(appContext).take(32)
            val (sync, chunks) = ClipboardTransferBuilder.build(clipId, origin, deviceId, formats)
            if (sendRaw(sync, chunks)) {
                Log.i(TAG, "Clipboard sent clip_id=${clipId.take(8)} formats=${sync.formats.size} chunks=${chunks.size}")
                postOutcome(onResult, ClipboardSendOutcome.SENT)
            } else {
                Log.w(TAG, "Clipboard not sent: connection lost")
                scheduleReconnect()
                postOutcome(onResult, ClipboardSendOutcome.NOT_CONNECTED)
            }
        }
    }

    private fun onTargetChanged() {
        if (!isEnabled) return
        executor.execute {
            if (!isEnabled) return@execute
            if (connected && connectedDeviceId == currentTargetDeviceId()) return@execute
            cancelReconnect()
            disconnectInternal()
            reconnectAttempt = 0
            if (!ensureConnected()) {
                scheduleReconnect()
            }
        }
    }

    /// Ensure a standalone TLS connection to the Mac's signaling port exists.
    /// Runs on the background executor. Reuses an existing connection if open.
    private fun ensureConnected(): Boolean {
        if (connected && tlsClient != null) return true
        // Fresh store so a device paired in this process is visible immediately.
        val paired = PairingStore(context = appContext).pairedDevicesSnapshot
        if (paired.isEmpty()) {
            Log.i(TAG, "Clipboard: no paired Macs")
            return false
        }
        val preferredId = currentTargetDeviceId()
        val ordered = ArrayList<PairedDevice>(paired.size)
        val preferredDevice = if (preferredId != null) {
            paired[preferredId] ?: paired.values.firstOrNull { it.deviceId.equals(preferredId, ignoreCase = true) }
        } else {
            null
        }
        if (preferredDevice != null) {
            ordered.add(preferredDevice)
        }
        paired.values.filter { it.deviceId != preferredDevice?.deviceId }.forEach { ordered.add(it) }

        val usbHost = UsbTunnelManager().signalingHost()
        for (device in ordered) {
            val candidates = mutableListOf<Pair<String, Int>>()
            if (usbHost.isNotEmpty()) {
                candidates.add(usbHost to UsbTunnelManager.TLS_SERVER_PORT)
            }
            if (device.host.isNotEmpty() && device.port > 0 && !UsbTunnelManager.isLoopback(device.host)) {
                candidates.add(device.host to device.port)
            }
            for ((host, port) in candidates) {
                if (attemptConnect(device, host, port)) return true
            }
        }
        // Stored host may be a USB loopback address or a stale Wi-Fi IP. Discover
        // the paired Macs on the current LAN and retry over Wi-Fi.
        val discovered = discoverMacs(ordered.map { it.deviceId })
        for (device in ordered) {
            val target = discovered[device.deviceId] ?: continue
            if (attemptConnect(device, target.first, target.second)) return true
        }
        Log.w(TAG, "Clipboard: cannot reach Mac for clipboard sync")
        return false
    }

    private fun currentTargetDeviceId(): String? {
        ShareSession.activeMacDeviceId()?.takeIf { it.isNotEmpty() }?.let { return it }
        return prefs.getString(KEY_CURRENT_MAC, null)?.takeIf { it.isNotEmpty() }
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
            executor.execute {
                if (tlsClient === client) {
                    connected = false
                    tlsClient = null
                    connectedDeviceId = null
                    if (isEnabled) scheduleReconnect()
                }
            }
        }
        return try {
            client.connect(host, port)
            client.startReceiving()
            tlsClient = client
            connected = true
            connectedDeviceId = device.deviceId
            reconnectAttempt = 0
            Log.i(TAG, "ClipboardSender: connected to $host:$port device=${device.deviceId.take(8)}")
            rememberCurrentMac(device.deviceId)
            flushPending()
            connected
        } catch (e: Exception) {
            Log.e(TAG, "ClipboardSender: connect failed host=$host port=$port: ${e.javaClass.simpleName}: ${e.message}")
            try { client.close() } catch (_: Exception) {}
            false
        }
    }

    private fun rememberCurrentMac(deviceId: String) {
        val current = prefs.getString(KEY_CURRENT_MAC, null)
        if (current == null || !current.equals(deviceId, ignoreCase = true)) {
            prefs.edit().putString(KEY_CURRENT_MAC, deviceId).apply()
        }
    }

    private fun discoverMacs(wantedIds: List<String>): Map<String, Pair<String, Int>> {
        if (wantedIds.isEmpty()) return emptyMap()
        val discovery = NsdDiscovery(appContext)
        val latch = CountDownLatch(1)
        val found = Collections.synchronizedMap(HashMap<String, Pair<String, Int>>())
        try {
            discovery.discover { service ->
                val id = service.macDeviceId ?: return@discover
                val matchedId = wantedIds.firstOrNull { it.equals(id, ignoreCase = true) } ?: return@discover
                val previous = found.putIfAbsent(matchedId, service.host to service.port)
                if (previous == null) {
                    Log.i(TAG, "ClipboardSender: discovered Mac at ${service.host}:${service.port}")
                    if (matchedId == wantedIds.first() || wantedIds.all { found.containsKey(it) }) {
                        latch.countDown()
                    }
                }
            }
            latch.await(3, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.w(TAG, "ClipboardSender: discovery failed: ${e.javaClass.simpleName}: ${e.message}")
        } finally {
            discovery.shutdown()
        }
        if (found.isEmpty()) {
            Log.w(TAG, "ClipboardSender: paired Mac not found on LAN")
        }
        return found.toMap()
    }

    private fun scheduleReconnect() {
        if (!isEnabled) return
        if (reconnectFuture != null) return
        val delay = clipboardReconnectDelayMs(reconnectAttempt)
        reconnectAttempt++
        Log.i(TAG, "Clipboard: reconnect scheduled in ${delay}ms")
        reconnectFuture = try {
            executor.schedule({
                reconnectFuture = null
                if (!isEnabled) return@schedule
                if (!ensureConnected()) {
                    scheduleReconnect()
                } else {
                    reconnectAttempt = 0
                }
            }, delay, TimeUnit.MILLISECONDS)
        } catch (e: Exception) {
            Log.w(TAG, "Clipboard: reconnect schedule failed: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun cancelReconnect() {
        reconnectFuture?.cancel(false)
        reconnectFuture = null
    }

    private fun disconnectInternal() {
        connected = false
        connectedDeviceId = null
        val client = tlsClient
        tlsClient = null
        try { client?.close() } catch (_: Exception) {}
    }

    private fun postOutcome(onResult: ((ClipboardSendOutcome) -> Unit)?, outcome: ClipboardSendOutcome) {
        if (onResult == null) return
        mainHandler.post { onResult(outcome) }
    }

    private fun sendCurrentClipInternal(onResult: ((ClipboardSendOutcome) -> Unit)?) {
        if (!isSendEnabled) {
            postOutcome(onResult, ClipboardSendOutcome.SEND_DISABLED)
            return
        }
        val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = try {
            cm.primaryClip
        } catch (e: Exception) {
            Log.w(TAG, "sendCurrentClip: clipboard read failed: ${e.javaClass.simpleName}")
            null
        }
        if (clip == null || clip.itemCount == 0) {
            Log.i(TAG, "sendCurrentClip: no clipboard content")
            postOutcome(onResult, ClipboardSendOutcome.NOTHING_TO_SEND)
            return
        }
        if (isSensitiveClip(clip)) {
            Log.i(TAG, "sendCurrentClip: skipping sensitive clipboard")
            postOutcome(onResult, ClipboardSendOutcome.SENSITIVE_SKIPPED)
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
            if (!addFormat("text/plain", text.toString().toByteArray(Charsets.UTF_8))) {
                postOutcome(onResult, ClipboardSendOutcome.UNSUPPORTED_OR_OVERSIZED)
                return
            }
        }
        val html = item.htmlText
        if (html != null) {
            if (!addFormat("text/html", html.toString().toByteArray(Charsets.UTF_8))) {
                postOutcome(onResult, ClipboardSendOutcome.UNSUPPORTED_OR_OVERSIZED)
                return
            }
        }
        val uri = item.uri
        if (uri != null) {
            val image = readPngUri(uri)
            if (image.oversized) {
                postOutcome(onResult, ClipboardSendOutcome.UNSUPPORTED_OR_OVERSIZED)
                return
            }
            if (image.data != null) {
                if (!addFormat("image/png", image.data)) {
                    postOutcome(onResult, ClipboardSendOutcome.UNSUPPORTED_OR_OVERSIZED)
                    return
                }
            }
        }

        if (formats.isEmpty()) {
            Log.i(TAG, "sendCurrentClip: no supported clipboard content")
            postOutcome(onResult, ClipboardSendOutcome.NOTHING_TO_SEND)
            return
        }

        val clipId = UUID.randomUUID().toString().lowercase()
        val origin = "android"
        val deviceId = CertificateStore.deviceFingerprintHex(appContext).take(32)
        val (sync, chunks) = ClipboardTransferBuilder.build(clipId, origin, deviceId, formats)

        if (sendRaw(sync, chunks)) {
            Log.i(TAG, "Clipboard sent clip_id=${clipId.take(8)} formats=${sync.formats.size} chunks=${chunks.size}")
            postOutcome(onResult, ClipboardSendOutcome.SENT)
        } else {
            Log.w(TAG, "Clipboard not sent: connection lost")
            scheduleReconnect()
            postOutcome(onResult, ClipboardSendOutcome.NOT_CONNECTED)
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
        Log.i(TAG, "clipboard_sync received clip_id=${sync.clipId.take(8)} origin=${sync.origin} formats=${sync.formats.size} chunks=${sync.chunkCounts.sum()}")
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
                Log.e(TAG, "clipboard inline hash mismatch clip_id=${clipId.take(8)}")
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
        Log.i(TAG, "clipboard applied clip_id=${clipId.take(8)} formats=${transfer.formats.size}")
    }

    private fun onClipboardChunk(chunk: ClipboardChunk) {
        if (!isReceiveEnabled) return
        Log.d(TAG, "clipboard_chunk received clip_id=${chunk.clipId.take(8)} fmt=${chunk.formatIndex} idx=${chunk.index}/${chunk.total}")
        val transfer = clipboardTransfers[chunk.clipId] ?: return
        if (chunk.formatIndex !in transfer.formats.indices ||
            chunk.total != transfer.chunkCounts[chunk.formatIndex] ||
            chunk.index !in 0 until chunk.total ||
            transfer.formats[chunk.formatIndex].data != null
        ) {
            Log.e(TAG, "clipboard_chunk invalid metadata clip_id=${chunk.clipId.take(8)}")
            clipboardTransfers.remove(chunk.clipId)
            return
        }
        val computedHash = sha256Hex(chunk.data)
        if (computedHash != chunk.sha256) {
            Log.e(TAG, "clipboard_chunk hash mismatch clip_id=${chunk.clipId.take(8)}")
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
                    Log.e(TAG, "clipboard inline hash mismatch clip_id=${chunk.clipId.take(8)}")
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
                        Log.e(TAG, "clipboard size mismatch clip_id=${chunk.clipId.take(8)}")
                        clipboardTransfers.remove(chunk.clipId)
                        return
                    }
                    System.arraycopy(piece, 0, assembled, pos, piece.size)
                    pos += piece.size
                }
                if (!complete) { allComplete = false; break }
                if (pos != fmt.size) {
                    Log.e(TAG, "clipboard size mismatch clip_id=${chunk.clipId.take(8)}")
                    clipboardTransfers.remove(chunk.clipId)
                    return
                }
                val assembledHash = sha256Hex(assembled)
                if (assembledHash != fmt.sha256) {
                    Log.e(TAG, "clipboard full hash mismatch clip_id=${chunk.clipId.take(8)}")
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
        Log.i(TAG, "clipboard applied clip_id=${chunk.clipId.take(8)} formats=${transfer.formats.size}")
    }

    private fun applyClipboardToSystem(formats: List<ClipboardFormat>, data: Map<Int, ByteArray>) {
        val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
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
                    val file = java.io.File(appContext.cacheDir, "mirroring_clip.png")
                    file.writeBytes(pngData)
                    val uri = FileProvider.getUriForFile(
                        appContext,
                        "${appContext.packageName}.fileprovider",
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

    private fun isSensitiveClip(clip: ClipData): Boolean {
        val extras = clip.description.extras ?: return false
        return extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false)
    }

    private data class UriReadResult(val data: ByteArray?, val oversized: Boolean)

    private fun readPngUri(uri: android.net.Uri): UriReadResult {
        val mime = try {
            appContext.contentResolver.getType(uri)?.lowercase()
        } catch (e: Exception) {
            Log.w(TAG, "Failed to resolve URI MIME: ${e.javaClass.simpleName}")
            null
        }
        if (mime != "image/png") {
            Log.w(TAG, "Skipping clipboard URI with unsupported MIME=${mime ?: "unknown"}")
            return UriReadResult(null, false)
        }
        return try {
            appContext.contentResolver.openInputStream(uri)?.use { input ->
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
        // Queue for resend before attempting delivery.
        pendingClipboard[sync.clipId] = Pair(sync, chunks)
        val client = tlsClient ?: return false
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
            if (tlsClient === client) {
                connected = false
                connectedDeviceId = null
                tlsClient = null
            }
            try { client.close() } catch (_: Exception) {}
            return false
        }
    }

    /// Resends all clipboard payloads queued while disconnected. Called after reconnect.
    private fun flushPending() {
        if (pendingClipboard.isEmpty()) return
        Log.i(TAG, "ClipboardSender: resending ${pendingClipboard.size} pending clipboard item(s)")
        val toSend = pendingClipboard.toMap()
        for ((clipId, pair) in toSend) {
            val (sync, chunks) = pair
            Log.i(TAG, "ClipboardSender: resending clip_id=${clipId.take(8)} formats=${sync.formats.size} chunks=${chunks.size}")
            if (!sendRaw(sync, chunks)) break
        }
    }

    private fun sha256Hex(data: ByteArray): String {
        return java.security.MessageDigest.getInstance("SHA-256").digest(data)
            .joinToString("") { "%02x".format(it) }
    }
}
