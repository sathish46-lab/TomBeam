package com.mirroring.android.screen.session

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.content.FileProvider
import com.mirroring.android.AppVariant
import com.mirroring.android.media.MediaCrypto
import com.mirroring.android.media.MediaTransport
import com.mirroring.android.media.TcpMediaTransport
import com.mirroring.android.media.UdpMediaTransport
import com.mirroring.android.media.allocateLocalMediaPort
import com.mirroring.android.network.ClipboardChunk
import com.mirroring.android.network.ClipboardFormat
import com.mirroring.android.network.ClipboardSync
import com.mirroring.android.network.ConnectionFailed
import com.mirroring.android.network.KeyframeRequest
import com.mirroring.android.network.PairRequest
import com.mirroring.android.network.PairResult
import com.mirroring.android.network.PinnedTlsClient
import com.mirroring.android.network.ProtocolParser
import com.mirroring.android.network.SessionAnswer
import com.mirroring.android.network.SessionOffer
import com.mirroring.android.network.SessionStarted
import com.mirroring.android.network.SessionStopped
import com.mirroring.android.usb.UsbTunnelManager
import com.mirroring.android.ui.state.DebugStats
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.Base64
import java.util.Collections
import java.util.HashSet
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManager

class ShareSession private constructor(
    private val context: Context,
    private val pinnedFingerprintSha256: String,
    private val keyManagers: Array<KeyManager>,
    private var host: String,
    private var mediaHost: String,
    private var port: Int,
    private val macDeviceId: String,
    private val myDeviceId: String,
    private val myDeviceName: String,
    private val audioEnabled: Boolean = false,
    private val onStats: ((DebugStats) -> Unit)? = null,
    private val onError: ((ShareErrorKind, String?) -> Unit)? = null,
) {

    companion object {
        const val TAG = "ShareSession"
        private const val DEFAULT_FPS = 60
        private const val BITRATE_BPS = 6_000_000
        private const val KEYFRAME_INTERVAL_MS = 5000 // infrequent IDR; keep latency low
        private const val LINK_TIMEOUT_MS = 3000L
        private var instance: ShareSession? = null

        fun start(
            context: Context,
            resultCode: Int,
            resultData: android.content.Intent,
            pinnedFingerprintSha256: String,
            keyManagers: Array<KeyManager>,
            host: String,
            mediaHost: String,
            port: Int,
            macDeviceId: String,
            myDeviceId: String,
            myDeviceName: String,
            onStopped: (() -> Unit)?,
            audioEnabled: Boolean = false,
            onStats: ((DebugStats) -> Unit)? = null,
            onError: ((ShareErrorKind, String?) -> Unit)? = null,
        ) {
            stopExisting()
            instance = ShareSession(
                context, pinnedFingerprintSha256, keyManagers,
                host, mediaHost, port, macDeviceId, myDeviceId, myDeviceName,
                audioEnabled, onStats, onError,
            )
            instance!!.start(resultCode, resultData, onStopped)
        }

        fun stop() {
            instance?.stop()
            instance = null
        }

        fun stopExisting() {
            instance?.stop()
            instance = null
        }

        fun onSignalingMessage(json: String) {
            instance?.onSignalingMessage(json)
        }

        fun isSharing(): Boolean = instance != null

        /// Mac device id of the active sharing session, if any.
        fun activeMacDeviceId(): String? = instance?.macDeviceId

        /// Trigger an immediate reconnect on the active session instance.
        fun attemptReconnect() {
            instance?.attemptReconnect()
        }

        fun sendClipboard(sync: ClipboardSync, chunks: List<ClipboardChunk>) {
            instance?.sendClipboard(sync, chunks)
        }

        fun onClipboardSync(sync: ClipboardSync) {
            instance?.onClipboardSync(sync)
        }

        fun onClipboardChunk(chunk: ClipboardChunk) {
            instance?.onClipboardChunk(chunk)
        }
    }

    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "ShareSession-Executor")
    }
    private val scheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "ShareSession-Scheduler")
    }

    @Volatile private var state: SessionState = SessionState.IDLE
    private var mediaGeneration = 0

    /// Media transport inside Wi-Fi: "tcp", "udp", or "auto". Read from TestControlHost at session start.
    private var mediaTransportMode: String = "tcp"

    @Volatile private var activeTransport: String = "wifi"

    /// Current encoder bitrate in bps (starts at BITRATE_BPS, adapted at runtime).
    private var currentBitrateBps = BITRATE_BPS
    private var currentFps = DEFAULT_FPS
    /// User-requested bitrate cap from session_offer video.bitrate_bps.
    private var userCapBitrateBps = BITRATE_BPS
    /// Last time the bitrate was adjusted (ms), for the 5%/s raise limit.
    private var lastAdjustmentMs = 0L

    private var encoder: H264ScreenEncoder? = null
    private var audioCapture: AacAudioCapture? = null
    @Volatile private var lastAudioConfig: ByteArray? = null
    @Volatile private var mediaTransport: MediaTransport? = null
    private var tlsClient: PinnedTlsClient? = null
    private var sessionId: String? = null

    /// Clipboard echo suppression: clip_ids received from the peer.
    private val seenClipIds = Collections.synchronizedSet(HashSet<String>())
    /// Echo key (sha256 of primary flavor) for the most recently applied remote clip.
    private var lastRemoteClipHash: String? = null
    /// In-progress clipboard chunk reassembly, keyed by clip_id.
    private val clipboardTransfers = Collections.synchronizedMap(HashMap<String, ClipboardTransferState>())

    private var reconnectAttempts = 0
    private val RECONNECT_BASE_INTERVAL_MS = 1000L
    private val MAX_RECONNECT_INTERVAL_MS = 30_000L
    private val MAX_RECONNECT_TOTAL_MS = 120_000L
    private var reconnectStartTimeMs: Long = 0
    private var reconnectFuture: java.util.concurrent.ScheduledFuture<*>? = null

    @Volatile private var wasSharingBeforeLoss = false
    @Volatile private var lastPongTimeMs: Long = 0
    @Volatile private var lastRttMs: Int = 0
    private var statsFuture: java.util.concurrent.ScheduledFuture<*>? = null
    private var lastBytesSent: Long = 0
    private var lastFramesSent: Long = 0
    private var lastFramesDropped: Long = 0
    private var lastFramesDiscarded: Long = 0
    private var lastStatsTimeMs: Long = 0

    private var onStopped: (() -> Unit)? = null

    private enum class SessionState { IDLE, CONNECTING, LIVE, CLOSING }

    fun start(
        resultCode: Int,
        resultData: android.content.Intent,
        onStopped: (() -> Unit)?,
    ) {
        this.onStopped = onStopped
        Log.d(TAG, "start() thread=${Thread.currentThread().name} host=$host mediaHost=$mediaHost port=$port")
        executor.execute {
            Log.d(TAG, "ShareSession executor started")
            try {
                if (state == SessionState.CLOSING) {
                    Log.w(TAG, "start() ignored — session is closing")
                    return@execute
                }
                wasSharingBeforeLoss = false
                state = SessionState.CONNECTING
                mediaTransportMode = com.mirroring.android.domain.TestControlHost.mediaTransport
                val capture = H264ScreenEncoder(
                    context = context,
                    resultCode = resultCode,
                    resultData = resultData,
                    bitrateBps = BITRATE_BPS,
                    fps = currentFps,
                    onFrame = { nals, presentationTimeUs, keyframe ->
                        // Called on the encoder thread. sendNals() is non-blocking
                        // and keeps only the newest frame, so send directly to
                        // avoid an extra executor hop on the latency path.
                        if (state == SessionState.LIVE) {
                            mediaTransport?.sendNals(nals, presentationTimeUs, keyframe)
                        }
                    },
                    onError = { message ->
                        try { executor.execute { handleEncoderError(message) } } catch (_: Exception) {}
                    },
                    onStopped = {
                        try {
                            executor.execute {
                                if (state != SessionState.CLOSING) {
                                    state = SessionState.CLOSING
                                    sendSessionStopped("capture_stopped")
                                    tearDown()
                                }
                            }
                        } catch (_: Exception) {}
                    },
                )
                encoder = capture
                capture.start()
                startAudioCapture(capture)
                Log.d(TAG, "capture.start() done, calling beginSession()")
                if (!beginSession()) {
                    Log.e(TAG, "beginSession() returned false — tearing down")
                    state = SessionState.CLOSING
                    tearDown()
                    return@execute
                }
                Log.d(TAG, "beginSession() succeeded")
                startStats()
                Log.d(TAG, "start() complete — state=CONNECTING thread=${Thread.currentThread().name}")
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start share session", e)
                state = SessionState.CLOSING
                reportError(ShareErrorKind.ConnectionFailed, e.javaClass.simpleName)
                tearDown()
            }
        }
    }

    private fun startAudioCapture(capture: H264ScreenEncoder) {
        if (!audioEnabled) {
            Log.d(TAG, "Audio capture disabled for this share session")
            return
        }
        if (mediaTransportMode == "udp") {
            Log.i(TAG, "Audio capture skipped: UDP media transport does not carry audio yet")
            return
        }
        val projection = capture.currentProjection()
        if (projection == null) {
            Log.w(TAG, "Audio capture skipped: MediaProjection unavailable")
            return
        }
        val audio = AacAudioCapture(
            context = context,
            projection = projection,
            onConfig = { config ->
                lastAudioConfig = config.copyOf()
                if (state == SessionState.LIVE) {
                    mediaTransport?.sendAudioConfig(config)
                }
            },
            onFrame = { accessUnit, timestampUs ->
                if (state == SessionState.LIVE) {
                    mediaTransport?.sendAudioFrame(accessUnit, timestampUs)
                }
            },
            onError = { message -> Log.w(TAG, "Audio capture error: $message") },
        )
        audioCapture = audio
        audio.start()
    }

    fun stop() {
        Log.d(TAG, "stop() thread=${Thread.currentThread().name}")
        wasSharingBeforeLoss = false
        if (state == SessionState.CLOSING) return
        state = SessionState.CLOSING
        stopReconnectTimer()
        try {
            executor.execute {
                sendSessionStopped("user_stopped")
                tearDown()
            }
        } catch (_: Exception) {
            tearDownSyncFallback()
        }
    }

    private fun handleEncoderError(message: String) {
        if (state == SessionState.CLOSING || state == SessionState.IDLE) return
        Log.e(TAG, "Encoder error: $message")
        state = SessionState.CLOSING
        reportError(ShareErrorKind.ConnectionFailed, message)
        sendSessionStopped("error")
        tearDown()
    }

    private fun startReconnectTimer(delayMs: Long = RECONNECT_BASE_INTERVAL_MS) {
        stopReconnectTimer()
        try {
            reconnectFuture = scheduler.schedule({
                try { executor.execute { attemptReconnect() } } catch (_: Exception) {}
            }, delayMs, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {}
    }

    private fun stopReconnectTimer() {
        reconnectFuture?.cancel(false)
        reconnectFuture = null
    }

    private fun onLinkLost(generation: Int) {
        if (generation != mediaGeneration) return
        if (state == SessionState.CLOSING || state == SessionState.IDLE) return
        if (state != SessionState.LIVE) return
        Log.i(TAG, "Media link lost — closing transport/TLS, keeping capture alive")
        state = SessionState.IDLE
        wasSharingBeforeLoss = true
        sendSessionStopped("connection_lost")
        closeNetwork()
        startReconnectTimer()
    }

    public fun attemptReconnect() {
        if (state == SessionState.CLOSING) {
            Log.d(TAG, "attemptReconnect ignored — state=$state")
            return
        }
        if (state == SessionState.LIVE || state == SessionState.CONNECTING) {
            Log.d(TAG, "attemptReconnect ignored — already $state")
            return
        }
        if (!wasSharingBeforeLoss) {
            Log.d(TAG, "attemptReconnect ignored — no prior live session")
            return
        }
        val now = System.currentTimeMillis()
        if (reconnectStartTimeMs > 0 && now - reconnectStartTimeMs > MAX_RECONNECT_TOTAL_MS) {
            Log.i(TAG, "Reconnect budget exhausted — stopping share session")
            stopReconnectTimer()
            wasSharingBeforeLoss = false
            state = SessionState.CLOSING
            tearDown()
            return
        }
        if (reconnectStartTimeMs == 0L) reconnectStartTimeMs = now
        reconnectAttempts++
        val backoffMs = minOf(
            RECONNECT_BASE_INTERVAL_MS * (1L shl (reconnectAttempts - 1).coerceAtMost(5)),
            MAX_RECONNECT_INTERVAL_MS,
        )
        Log.i(TAG, "Reconnect attempt $reconnectAttempts (backoff ${backoffMs}ms)")
        state = SessionState.CONNECTING
        closeNetwork()
        if (!beginSession()) {
            Log.e(TAG, "Reconnect failed — retrying with backoff")
            state = SessionState.IDLE
            startReconnectTimer(backoffMs)
            return
        }
    }

    public fun updateHostPort(newHost: String, newPort: Int) {
        host = newHost
        port = newPort
        Log.d(TAG, "Updated reconnect target to $host:$port")
    }

    private fun beginSession(): Boolean {
        val newSessionId = UUID.randomUUID().toString().replace("-", "").take(16)
        sessionId = newSessionId
        Log.d(TAG, "beginSession: host=$host mediaHost=$mediaHost port=$port")
        if (!connectTls()) {
            sessionId = null
            return false
        }
        val ssrc = MediaCrypto.generateSsrc()
        mediaGeneration++
        // Allocate a real local port (>=1024) for the offer media_port field.
        // Android connects to Mac's port (from session_answer) as the media client.
        val localMediaPort = allocateLocalMediaPort()
        sendOffer(newSessionId, localMediaPort, ssrc)
        return true
    }

    private fun sendOffer(
        session: String,
        localMediaPort: Int,
        ssrc: Long,
    ) {
        val (width, height) = H264ScreenEncoder.currentDisplaySize(context)
        val transportType = when {
            mediaTransportMode == "udp" -> "udp"
            UsbTunnelManager.isLoopback(host) -> "usb"
            else -> "wifi"
        }
        val payload = JSONObject()
            .put("type", "session_offer")
            .put("version", ProtocolParser.VERSION)
            .put("device_id", myDeviceId)
            .put("session_id", session)
            .put("direction", "android_to_mac")
            .put("transport", transportType)
            .put("media_port", localMediaPort)
            .put("video", JSONObject()
                .put("codec", "h264")
                .put("profile", "baseline")
                .put("level", if (currentFps > 30) 42 else 40)
                .put("width", width)
                .put("height", height)
                .put("fps", currentFps)
                .put("bitrate_bps", BITRATE_BPS)
                .put("keyframe_interval_ms", KEYFRAME_INTERVAL_MS)
            )
            .put("audio", JSONObject()
                .put("codec", "aac_lc")
                .put("sample_rate", 48000)
                .put("channels", 1)
                .put("bitrate_bps", 128_000)
            )
            .put("security", JSONObject()
                .put("ssrc", ssrc)
            )
        Log.d(TAG, "Sending session_offer session=$session localMediaPort=$localMediaPort")
        sendText(payload.toString())
    }

    private fun sendSessionStarted(session: String) {
        val payload = JSONObject()
            .put("type", "session_started")
            .put("version", ProtocolParser.VERSION)
            .put("device_id", myDeviceId)
            .put("session_id", session)
            .put("direction", "android_to_mac")
        sendText(payload.toString())
    }

    private fun sendSessionStopped(reason: String) {
        val session = sessionId ?: return
        val payload = JSONObject()
            .put("type", "session_stopped")
            .put("version", ProtocolParser.VERSION)
            .put("device_id", myDeviceId)
            .put("session_id", session)
            .put("reason", reason)
        sendText(payload.toString())
    }

    private fun sendText(text: String) {
        try { tlsClient?.sendText(text) } catch (e: Exception) {
            Log.e(TAG, "Failed to send signaling message", e)
        }
    }

    fun onSignalingMessage(json: String) {
        executor.execute {
            try {
                when (val message = ProtocolParser.parseSessionMessage(json)) {
                    is SessionAnswer -> onAnswer(message)
                    is KeyframeRequest -> onKeyframeRequest(message)
                    is SessionStopped -> onSessionStopped(message)
                    is ConnectionFailed -> onConnectionFailed(message)
                    is SessionStarted -> Log.d(TAG, "Session started by peer session=${message.sessionId}")
                    is ClipboardSync -> onClipboardSync(message)
                    is ClipboardChunk -> onClipboardChunk(message)
                    is SessionOffer, is PairRequest, is PairResult -> {
                        Log.w(TAG, "Ignoring unexpected message ${message.javaClass.simpleName}")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to parse signaling message", e)
            }
        }
    }

    private fun onAnswer(answer: SessionAnswer) {
        if (answer.sessionId != sessionId) {
            Log.w(TAG, "Ignoring stale answer session=${answer.sessionId} current=$sessionId")
            return
        }
        if (answer.transport != "wifi" && answer.transport != "usb" && answer.transport != "udp") {
            failNegotiation("Unsupported transport ${answer.transport}")
            return
        }
        if (answer.video.codec != "h264") {
            failNegotiation("Unsupported video codec ${answer.video.codec}")
            return
        }
        // Android is the media client: connect to Mac's media port from the answer.
        // For USB, connect over the adb reverse tunnel on 127.0.0.1.
        // For UDP, send datagrams to Mac's UDP media port (no TCP connect).
        val generation = mediaGeneration
        val targetMediaHost = if (answer.transport == "usb") "127.0.0.1" else mediaHost
        if (targetMediaHost.isEmpty()) {
            failNegotiation("No media host available for ${answer.transport}")
            return
        }
        Log.i(TAG, "MEDIA_STEP 3/8 media port and host chosen host=$targetMediaHost port=${answer.mediaPort} transport=${answer.transport}")
        val newTransport: MediaTransport = when (answer.transport) {
            "udp" -> {
                val secretHex = answer.security.mediaSecretHex
                    ?: run { failNegotiation("UDP answer missing media_secret_hex"); return@onAnswer }
                UdpMediaTransport.createFromSecret(secretHex, com.mirroring.android.media.UdpDirection.PHONE_TO_MAC).apply {
                    setRemote(host = targetMediaHost, port = answer.mediaPort)
                }
            }
            else -> TcpMediaTransport(
                host = targetMediaHost,
                port = answer.mediaPort,
                pinnedFingerprintSha256 = pinnedFingerprintSha256,
                keyManagers = keyManagers,
                sessionId = answer.sessionId,
                token = answer.security.token,
            )
        }
        activeTransport = answer.transport
        // Initialize adaptive bitrate from the offer's video.bitrate_bps (user cap).
        userCapBitrateBps = answer.video.bitrateBps.coerceAtLeast(1_000_000).coerceAtMost(20_000_000)
        currentBitrateBps = userCapBitrateBps
        lastAdjustmentMs = System.currentTimeMillis()
        newTransport.onStaleFrameDropped = {
            if (mediaGeneration == generation) {
                try {
                    executor.execute {
                        if (mediaGeneration == generation) encoder?.requestKeyframe()
                    }
                } catch (_: Exception) {}
            }
        }
        newTransport.onBitrateDown = { suggestedBps ->
            if (mediaGeneration == generation) {
                executor.execute {
                    if (mediaGeneration == generation) {
                        applyBitrateDown(suggestedBps)
                    }
                }
            }
        }
        newTransport.onBitrateUp = { suggestedBps ->
            if (mediaGeneration == generation) {
                executor.execute {
                    if (mediaGeneration == generation) {
                        applyBitrateUp(suggestedBps)
                    }
                }
            }
        }
        newTransport.onPong = { payload ->
            if (generation == mediaGeneration && payload.size >= 8) {
                val sentAt = TcpMediaTransport.readLong(payload, 0)
                val now = System.currentTimeMillis()
                lastRttMs = (now - sentAt).coerceIn(0L, 9_999L).toInt()
                lastPongTimeMs = now
                Log.d(TAG, "Pong received RTT=$lastRttMs ms now=$now")
            }
        }
        newTransport.onControl = { maxEdge, bitrateMbps, fps ->
            if (mediaGeneration == generation) {
                executor.execute {
                    if (mediaGeneration == generation) {
                        val requestedBps = if (bitrateMbps > 0) {
                            (bitrateMbps * 1_000_000).coerceAtLeast(1_000_000).coerceAtMost(20_000_000)
                        } else {
                            currentBitrateBps
                        }
                        val requestedFps = if (fps > 0) fps.coerceIn(1, 144) else currentFps
                        if (bitrateMbps > 0) {
                            userCapBitrateBps = requestedBps
                            currentBitrateBps = requestedBps
                            lastAdjustmentMs = System.currentTimeMillis()
                        }
                        currentFps = requestedFps
                        Log.d(TAG, "Control maxEdge=$maxEdge bitrate=$bitrateMbps Mbps fps=$requestedFps — resizing encoder (reason=mac_control, cap=$userCapBitrateBps)")
                        encoder?.resize(maxEdge, requestedBps, requestedFps)
                    }
                }
            }
        }
        if (!newTransport.connect()) {
            failNegotiation("Could not connect to Mac media port ${answer.mediaPort}")
            return
        }
        mediaTransport = newTransport
        lastAudioConfig?.let { newTransport.sendAudioConfig(it) }
        lastFramesDropped = 0
        lastFramesDiscarded = 0
        state = SessionState.LIVE
        wasSharingBeforeLoss = true
        reconnectAttempts = 0
        reconnectStartTimeMs = 0L
        stopReconnectTimer()
        lastPongTimeMs = System.currentTimeMillis()
        lastRttMs = 0
        encoder?.requestKeyframe()
        sendSessionStarted(answer.sessionId)
        Log.i(TAG, "Session LIVE session=${answer.sessionId} mediaPort=${answer.mediaPort} video=${answer.video.codec} ${answer.video.width}x${answer.video.height}@${answer.video.fps}")
    }

    private fun failNegotiation(message: String) {
        Log.e(TAG, "Negotiation failed: $message")
        val session = sessionId ?: return
        if (state == SessionState.CLOSING) return
        state = SessionState.CLOSING
        reportError(ShareErrorKind.ConnectionFailed, message)
        val payload = JSONObject()
            .put("type", "connection_failed")
            .put("version", ProtocolParser.VERSION)
            .put("device_id", myDeviceId)
            .put("session_id", session)
            .put("code", "negotiation_failed")
            .put("message", message.take(256))
        sendText(payload.toString())
        stopReconnectTimer()
        tearDown()
    }

    /// Lower the bitrate fast (15-25%) when congestion signals fire.
    /// Applied via MediaCodec setParameters(PARAMETER_KEY_VIDEO_BITRATE).
    private fun applyBitrateDown(suggestedBps: Int) {
        val now = System.currentTimeMillis()
        val dropRatio = 0.80 // 20% drop (within 15-25% range)
        val newBps = (suggestedBps * dropRatio).toInt().coerceAtLeast(1_000_000).coerceAtMost(userCapBitrateBps)
        if (newBps < currentBitrateBps) {
            currentBitrateBps = newBps
            lastAdjustmentMs = now
            Log.i(TAG, "Bitrate down: $currentBitrateBps bps (suggested=$suggestedBps reason=transport_callback)")
            encoder?.setBitrate(currentBitrateBps)
        }
    }

    /// Raise the bitrate slowly (~5% per second) when signals are clean.
    private fun applyBitrateUp(suggestedBps: Int) {
        val now = System.currentTimeMillis()
        if (now - lastAdjustmentMs < 1000) return // max one raise per second
        val raiseRatio = 1.05 // 5% per second
        val newBps = (suggestedBps * raiseRatio).toInt().coerceAtMost(userCapBitrateBps)
        if (newBps > currentBitrateBps) {
            currentBitrateBps = newBps
            lastAdjustmentMs = now
            Log.i(TAG, "Bitrate up: $currentBitrateBps bps (suggested=$suggestedBps reason=transport_callback)")
            encoder?.setBitrate(currentBitrateBps)
        }
    }

    private fun onKeyframeRequest(request: KeyframeRequest) {
        if (request.sessionId != sessionId) {
            Log.w(TAG, "Ignoring keyframe request for other session")
            return
        }
        Log.i(TAG, "Keyframe requested reason=${request.reason}")
        encoder?.requestKeyframe()
    }

    private fun onSessionStopped(stopped: SessionStopped) {
        if (stopped.sessionId != sessionId) return
        Log.i(TAG, "Session stopped by peer reason=${stopped.reason}")
        stopReconnectTimer()
        wasSharingBeforeLoss = false
        if (state == SessionState.CLOSING) return
        state = SessionState.CLOSING
        tearDown()
    }

    private fun onConnectionFailed(failed: ConnectionFailed) {
        if (failed.sessionId != sessionId) return
        Log.e(TAG, "Connection failed by peer code=${failed.code} message=${failed.message}")
        stopReconnectTimer()
        wasSharingBeforeLoss = false
        if (state == SessionState.CLOSING) return
        state = SessionState.CLOSING
        reportError(ShareErrorClassifier.fromConnectionFailed(failed.code), failed.message)
        tearDown()
    }

    // MARK: - Clipboard receive

    private fun isClipboardReceiveEnabled(): Boolean {
        return context.getSharedPreferences(AppVariant.prefsMain, Context.MODE_PRIVATE)
            .getBoolean("clipboard_receive_enabled", false)
    }

    private fun onClipboardSync(sync: ClipboardSync) {
        if (!isClipboardReceiveEnabled()) {
            Log.i(TAG, "clipboard_sync ignored: receive disabled clip_id=${sync.clipId.substring(0, 8)}")
            return
        }
        // Only accept from the paired pinned device. deviceId/sessionId validation
        // is handled by the caller context; here we trust the TLS-peer fingerprint.
        Log.i(TAG, "clipboard_sync received clip_id=${sync.clipId.substring(0, 8)} origin=${sync.origin} formats=${sync.formats.size} chunks=${sync.chunkCounts.sum()}")

        // Echo suppression.
        if (sync.chunkCounts.size != sync.formats.size) return
        if (seenClipIds.contains(sync.clipId)) return
        val primaryHash = sync.formats.firstOrNull()?.sha256
        if (primaryHash == lastRemoteClipHash) return

        // Initialize transfer state.
        val chunksNeeded = HashMap<Int, MutableMap<Int, ByteArray>>()
        for (i in sync.formats.indices) {
            val inline = sync.formats[i].data
            if (inline != null) {
                chunksNeeded[i] = hashMapOf(0 to inline)
            }
        }
        clipboardTransfers[sync.clipId] = ClipboardTransferState(
            clipId = sync.clipId,
            formats = sync.formats,
            chunkCounts = sync.chunkCounts,
            receivedChunks = chunksNeeded,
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
        if (!isClipboardReceiveEnabled()) return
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
        // Verify chunk hash.
        val computedHash = sha256Hex(chunk.data)
        if (computedHash != chunk.sha256) {
            Log.e(TAG, "clipboard_chunk hash mismatch clip_id=${chunk.clipId.substring(0, 8)}")
            clipboardTransfers.remove(chunk.clipId)
            return
        }
        val fmtChunks = transfer.receivedChunks[chunk.formatIndex] ?: hashMapOf()
        fmtChunks[chunk.index] = chunk.data
        transfer.receivedChunks[chunk.formatIndex] = fmtChunks

        // Check if all chunks for all formats are received.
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

        // All chunks received: verify full-payload hash per format, then apply.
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

        // Echo key = sha256 of primary flavor only.
        val primaryData = finalData[0]
        if (primaryData != null) {
            lastRemoteClipHash = sha256Hex(primaryData)
        }

        // Write to clipboard.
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

    private fun sha256Hex(data: ByteArray): String {
        return java.security.MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
    }

    private fun handleSignalingClosed() {
        if (state != SessionState.CONNECTING) return
        Log.e(TAG, "Mac closed the signaling connection before the session was live")
        state = SessionState.CLOSING
        reportError(ShareErrorClassifier.fromSignalingClosed(), "Mac closed the signaling connection")
        tearDown()
    }

    private fun reportError(kind: ShareErrorKind, detail: String?) {
        Log.e(TAG, "Share error kind=$kind detail=${detail ?: "none"}")
        try { onError?.invoke(kind, detail) } catch (_: Exception) {}
    }

    private fun closeNetwork() {
        mediaGeneration++
        val oldTransport = mediaTransport
        mediaTransport = null
        try { oldTransport?.close() } catch (_: Exception) {}
        val oldClient = tlsClient
        tlsClient = null
        try { oldClient?.stopReceiving() } catch (_: Exception) {}
        try { oldClient?.close() } catch (_: Exception) {}
    }

    private fun tearDown() {
        Log.d(TAG, "tearDown() thread=${Thread.currentThread().name} state=$state")
        wasSharingBeforeLoss = false
        stopStats()
        stopReconnectTimer()
        closeNetwork()
        sessionId = null
        val audio = audioCapture
        audioCapture = null
        lastAudioConfig = null
        try { audio?.stop() } catch (_: Exception) {}
        val capture = encoder
        encoder = null
        try { capture?.stop() } catch (_: Exception) {}
        try { scheduler.shutdown() } catch (_: Exception) {}
        try { executor.shutdown() } catch (_: Exception) {}
        val callback = onStopped
        onStopped = null
        if (callback != null) Handler(Looper.getMainLooper()).post(callback)
        state = SessionState.IDLE
        Log.d(TAG, "tearDown() complete — state=IDLE")
    }

    private fun tearDownSyncFallback() {
        try {
            closeNetwork()
            sessionId = null
            scheduler.shutdownNow()
            executor.shutdownNow()
            val callback = onStopped
            onStopped = null
            if (callback != null) Handler(Looper.getMainLooper()).post(callback)
        } catch (_: Exception) {}
    }

    private fun connectTls(): Boolean {
        Log.d(TAG, "connectTls() called host=$host port=$port")
        val client = PinnedTlsClient.createWithClientCert(
            pinnedFingerprintSha256.takeIf { it.isNotBlank() },
            keyManagers,
        )
        tlsClient = client
        client.setReceiveCallback { text -> onSignalingMessage(text) }
        client.setClosedCallback {
            try { executor.execute { handleSignalingClosed() } } catch (_: Exception) {}
        }
        return try {
            Log.d(TAG, "TLS connecting to $host:$port thread=${Thread.currentThread().name}")
            client.connect(host, port)
            client.startReceiving()
            true
        } catch (e: Exception) {
            Log.e(TAG, "TLS connect failed", e)
            if (!wasSharingBeforeLoss) {
                val kind = ShareErrorClassifier.fromTlsConnectFailure(
                    pinnedFingerprintSha256.takeIf { it.isNotBlank() },
                    client.observedServerFingerprint,
                    e,
                )
                reportError(kind, e.javaClass.simpleName)
            }
            try { client.stopReceiving() } catch (_: Exception) {}
            try { client.close() } catch (_: Exception) {}
            tlsClient = null
            false
        }
    }

    // ---- Stats + liveness ----

    private fun startStats() {
        stopStats()
        try {
            statsFuture = scheduler.scheduleAtFixedRate({
                try { executor.execute { updateStatsAndPing() } } catch (_: Exception) {}
            }, 0, 1000, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {}
    }

    private fun stopStats() {
        statsFuture?.cancel(false)
        statsFuture = null
    }

    private fun updateStatsAndPing() {
        if (state == SessionState.CLOSING) return
        val nowMs = System.currentTimeMillis()
        if (state == SessionState.LIVE) {
            val sent = mediaTransport?.sendPing(nowMs) ?: false
            Log.d(TAG, "Ping check: sent=$sent now=$nowMs lastPong=$lastPongTimeMs diff=${nowMs - lastPongTimeMs} timeout=$LINK_TIMEOUT_MS state=$state")
            if (nowMs - lastPongTimeMs > LINK_TIMEOUT_MS) {
                onLinkLost(mediaGeneration)
                return
            }
        }
        val media = mediaTransport
        val totalBytes = media?.bytesSent ?: 0L
        val totalFrames = media?.framesSent ?: 0L
        val timeDeltaMs = nowMs - lastStatsTimeMs
        val intervalSeconds = if (lastStatsTimeMs > 0 && timeDeltaMs > 0) timeDeltaMs / 1000.0 else 0.0
        var bitrateMbps = 0.0
        var fps = 0.0
        var framesDelta = 0L
        if (intervalSeconds > 0) {
            val bytesDelta = totalBytes - lastBytesSent
            framesDelta = totalFrames - lastFramesSent
            if (bytesDelta > 0) bitrateMbps = (bytesDelta * 8.0 / 1_000_000.0) / intervalSeconds
            if (framesDelta > 0) fps = framesDelta / intervalSeconds
        }
        lastBytesSent = totalBytes
        lastFramesSent = totalFrames
        lastStatsTimeMs = nowMs

        // ---- Adaptive bitrate (phone only, MediaCodec setParameters) ----
        // Signals in priority order: write() block time, queue wait time, RTT.
        if (state == SessionState.LIVE) {
            val media = mediaTransport
            if (media != null) {
                val writeBlockMsTotal = media.writeBlockMsTotal
                val queueWaitMsTotal = media.queueWaitMsTotal
                // Reset counters for the next second.
                media.writeBlockMsTotal = 0
                media.queueWaitMsTotal = 0
                val sampleCount = maxOf(1L, framesDelta)
                val writeBlockMs = writeBlockMsTotal / sampleCount
                val queueWaitMs = queueWaitMsTotal / sampleCount
                val rttMs = lastRttMs

                val reasons = AdaptiveBitratePolicy.congestionReasons(
                    transport = activeTransport,
                    writeBlockMs = writeBlockMs,
                    queueWaitMs = queueWaitMs,
                    rttMs = rttMs,
                )
                val congested = reasons.isNotEmpty()
                if (congested) {
                    // Drop fast: 20% (within 15-25% range).
                    val newBps = (currentBitrateBps * 0.80).toInt()
                        .coerceAtLeast(1_000_000).coerceAtMost(userCapBitrateBps)
                    if (newBps < currentBitrateBps) {
                        currentBitrateBps = newBps
                        lastAdjustmentMs = nowMs
                        Log.i(TAG, "Adaptive bitrate down: $currentBitrateBps bps " +
                            "reason=${reasons.joinToString("+")} " +
                            "(avgWriteBlock=$writeBlockMs ms, avgQueueWait=$queueWaitMs ms, RTT=$rttMs ms)")
                        encoder?.setBitrate(currentBitrateBps)
                    }
                } else {
                    // Raise slowly: ~5% per second, within user cap.
                    if (nowMs - lastAdjustmentMs >= 1000) {
                        val newBps = (currentBitrateBps * 1.05).toInt()
                            .coerceAtMost(userCapBitrateBps)
                        if (newBps > currentBitrateBps) {
                            currentBitrateBps = newBps
                            lastAdjustmentMs = nowMs
                            Log.i(TAG, "Adaptive bitrate up: $currentBitrateBps bps " +
                                "reason=clean_link " +
                                "(avgWriteBlock=$writeBlockMs ms, avgQueueWait=$queueWaitMs ms, RTT=$rttMs ms)")
                            encoder?.setBitrate(currentBitrateBps)
                        }
                    }
                }
            }
        }

        val encoderStats = encoder?.consumeStats()
        if (state == SessionState.LIVE) {
            val mediaNow = mediaTransport
            val droppedTotal = mediaNow?.framesDropped ?: 0L
            val discardedTotal = mediaNow?.framesDiscarded ?: 0L
            val droppedDelta = maxOf(0L, droppedTotal - lastFramesDropped)
            val discardedDelta = maxOf(0L, discardedTotal - lastFramesDiscarded)
            lastFramesDropped = droppedTotal
            lastFramesDiscarded = discardedTotal
            val producedBps = if (encoderStats != null && intervalSeconds > 0) {
                (encoderStats.producedBytes * 8.0 / intervalSeconds).toLong()
            } else 0L
            Log.i(TAG, "MEDIASTATS session=${sessionId?.take(8) ?: "none"} " +
                "cfg_bps=${encoderStats?.configuredBitrateBps ?: 0} " +
                "real_bps=$producedBps " +
                "frames_out=${encoderStats?.framesOut ?: 0} " +
                "max_frame=${encoderStats?.maxFrameBytes ?: 0} " +
                "keyframes=${encoderStats?.keyframes ?: 0} " +
                "dropped=${droppedDelta + discardedDelta} " +
                "queue_drops=$droppedDelta discard_skips=$discardedDelta " +
                "keyframe_requests=${encoderStats?.keyframeRequests ?: 0} " +
                "audio_frames=${mediaNow?.audioFramesSent ?: 0} " +
                "audio_drops=${mediaNow?.audioFramesDropped ?: 0}")
        }

        val stats = DebugStats(
            fps = fps.toInt(),
            bitrateMbps = bitrateMbps,
            rttMs = lastRttMs,
            framesPerSecond = fps.toInt(),
        )
        try { onStats?.invoke(stats) } catch (_: Exception) {}
    }

    // MARK: - Clipboard send

    fun sendClipboard(sync: ClipboardSync, chunks: List<ClipboardChunk>) {
        val payload = JSONObject()
            .put("type", sync.type)
            .put("version", sync.version)
            .put("device_id", sync.deviceId)
            if (sync.sessionId != null) payload.put("session_id", sync.sessionId)
            payload.put("clip_id", sync.clipId)
            .put("origin", sync.origin)
        val formatsArr = JSONArray()
        for (fmt in sync.formats) {
            val fmtObj = JSONObject()
                .put("mime", fmt.mime)
                .put("size", fmt.size)
                .put("sha256", fmt.sha256)
            if (fmt.data != null) fmtObj.put("data", Base64.getEncoder().encodeToString(fmt.data))
            formatsArr.put(fmtObj)
        }
        payload.put("formats", formatsArr)
        payload.put("chunk_counts", JSONArray(sync.chunkCounts))
        sendText(payload.toString())
        for (chunk in chunks) {
            val chunkPayload = JSONObject()
                .put("type", chunk.type)
                .put("version", chunk.version)
                .put("device_id", chunk.deviceId)
                if (chunk.sessionId != null) chunkPayload.put("session_id", chunk.sessionId)
                chunkPayload.put("clip_id", chunk.clipId)
                .put("format_index", chunk.formatIndex)
                .put("index", chunk.index)
                .put("total", chunk.total)
                .put("data", Base64.getEncoder().encodeToString(chunk.data))
                .put("sha256", chunk.sha256)
            sendText(chunkPayload.toString())
        }
    }
}

data class ClipboardTransferState(
    val clipId: String,
    val formats: List<ClipboardFormat>,
    val chunkCounts: List<Int>,
    var receivedChunks: MutableMap<Int, MutableMap<Int, ByteArray>>,
)
