package com.mirroring.android.screen.session

import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.WindowManager
import org.json.JSONObject
import org.webrtc.EglBase
import org.webrtc.HardwareVideoEncoderFactory
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.RTCStatsCollectorCallback
import org.webrtc.RTCStatsReport
import org.webrtc.ScreenCapturerAndroid
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.SurfaceTextureHelper
import org.webrtc.VideoSource
import org.webrtc.VideoTrack
import com.mirroring.android.network.PinnedTlsClient
import com.mirroring.android.ui.state.DebugStats
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManager

class ShareSession private constructor(
    private val context: Context,
    private val pinnedFingerprintSha256: String,
    private val keyManagers: Array<KeyManager>,
    private var host: String,
    private var port: Int,
    private val macDeviceId: String,
    private val myDeviceId: String,
    private val myDeviceName: String,
    private val onStats: ((DebugStats) -> Unit)? = null,
) {

    companion object {
        const val TAG = "ShareSession"
        private var instance: ShareSession? = null
        private var factoryInitialized = false

        fun start(
            context: Context,
            resultCode: Int,
            resultData: android.content.Intent,
            pinnedFingerprintSha256: String,
            keyManagers: Array<KeyManager>,
            host: String,
            port: Int,
            macDeviceId: String,
            myDeviceId: String,
            myDeviceName: String,
            onStopped: (() -> Unit)?,
            onStats: ((DebugStats) -> Unit)? = null,
        ) {
            stopExisting()
            instance = ShareSession(
                context, pinnedFingerprintSha256, keyManagers,
                host, port, macDeviceId, myDeviceId, myDeviceName,
                onStats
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

        /// Trigger an immediate reconnect on the active session instance.
        fun attemptReconnect() {
            instance?.attemptReconnect()
        }
    }

    // Single-threaded executor: ALL session operations run here.
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "ShareSession-Executor")
    }
    // Scheduled executor for stats polls and reconnect retries.
    private val scheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "ShareSession-Scheduler")
    }

    // State machine: IDLE -> CONNECTING -> LIVE -> CLOSING
    @Volatile private var state: SessionState = SessionState.IDLE

    // Generation number: incremented on every new PeerConnection.
    // Callbacks from an older generation are ignored.
    private var pcGeneration = 0

    private var capturer: ScreenCapturerAndroid? = null
    private var surfaceTextureHelper: SurfaceTextureHelper? = null
    private var eglBase: EglBase? = null
    private var encoderFactory: org.webrtc.VideoEncoderFactory? = null
    // Kept alive across reconnects; disposed only on final stop.
    private var peerConnectionFactory: PeerConnectionFactory? = null
    // Closed and disposed on reconnect AND on final stop.
    private var peerConnection: PeerConnection? = null
    // Kept alive across reconnects; disposed only on final stop.
    private var videoSource: VideoSource? = null
    // Kept alive across reconnects; disposed only on final stop.
    private var videoTrack: VideoTrack? = null

    private var tlsClient: PinnedTlsClient? = null
    private var sessionId: String? = null
    private var remoteDescriptionSet = false
    private val pendingRemoteCandidates = mutableListOf<IceCandidate>()
    private var displayManager: DisplayManager? = null
    private var displayListener: DisplayManager.DisplayListener? = null
    private var captureWidth = 0
    private var captureHeight = 0

    // Reconnect retry state (tied to network, exponential backoff, 2-minute cap).
    private var reconnectAttempts = 0
    private val RECONNECT_BASE_INTERVAL_MS = 2000L
    private val MAX_RECONNECT_INTERVAL_MS = 30_000L
    private val MAX_RECONNECT_TOTAL_MS = 120_000L // 2 minutes
    private var reconnectStartTimeMs: Long = 0
    private var reconnectFuture: java.util.concurrent.ScheduledFuture<*>? = null

    // True while a session was live before connection loss. NetworkMonitor uses
    // this to decide whether to trigger an automatic re-offer on Wi-Fi return.
    private var wasSharingBeforeLoss = false

    // Stats collection for debug overlay
    private var statsFuture: java.util.concurrent.ScheduledFuture<*>? = null
    private var lastBytesSent: Long = 0
    private var lastFramesEncoded: Int = 0
    private var lastStatsTimeMs: Long = 0

    private var onStopped: (() -> Unit)? = null

    private enum class SessionState { IDLE, CONNECTING, LIVE, CLOSING }

    fun start(
        resultCode: Int,
        resultData: android.content.Intent,
        onStopped: (() -> Unit)?
    ) {
        this.onStopped = onStopped
        Log.d(TAG, "start() thread=${Thread.currentThread().name}")
        executor.execute {
            try {
                if (state == SessionState.CLOSING) {
                    Log.w(TAG, "start() ignored — session is closing")
                    return@execute
                }
                wasSharingBeforeLoss = false
                state = SessionState.CONNECTING
                startPeerConnection()
                startCapture(resultCode, resultData)
                if (!beginSession()) return@execute
                sendOffer()
                startStats()
                Log.d(TAG, "start() complete — state=CONNECTING thread=${Thread.currentThread().name}")
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start share session", e)
                stop()
            }
        }
    }

    fun stop() {
        Log.d(TAG, "stop() thread=${Thread.currentThread().name}")
        wasSharingBeforeLoss = false
        state = SessionState.CLOSING
        stopReconnectTimer()
        executor.execute {
            tearDown()
        }
    }

    /// ICE died: close and dispose the PeerConnection only, keep
    /// MediaProjection + capture + foreground service running, then retry.
    private fun onIceLost(generation: Int) {
        if (generation != pcGeneration) {
            Log.d(TAG, "Ignoring stale ICE-lost callback gen=$generation current=$pcGeneration")
            return
        }
        if (state == SessionState.CLOSING || state == SessionState.IDLE) {
            Log.d(TAG, "ICE-lost ignored — state=$state")
            return
        }
        Log.i(TAG, "ICE lost — closing PeerConnection gen=$generation, keeping capture alive")

        val pc = peerConnection
        if (pc != null) {
            peerConnection = null
            Log.d(TAG, "Closing PeerConnection gen=$generation thread=${Thread.currentThread().name}")
            pc.close()
            Log.d(TAG, "Disposing PeerConnection gen=$generation thread=${Thread.currentThread().name}")
            pc.dispose()
        }
        remoteDescriptionSet = false
        pendingRemoteCandidates.clear()

        sendSessionStopped("connection_lost")
        startReconnectTimer()

        state = SessionState.IDLE
        Log.d(TAG, "ICE-lost cleanup complete — state=IDLE (capture still running)")
    }

    private fun startReconnectTimer(delayMs: Long = RECONNECT_BASE_INTERVAL_MS) {
        stopReconnectTimer()
        reconnectFuture = scheduler.schedule({
            executor.execute {
                attemptReconnect()
            }
        }, delayMs, TimeUnit.MILLISECONDS)
    }

    private fun stopReconnectTimer() {
        reconnectFuture?.cancel(false)
        reconnectFuture = null
    }

    /// Build a fresh PeerConnection and send a new offer, reusing the existing
    /// capturer. Re-establishes TLS first (the old socket may be dead after a
    /// network flap), then creates a new PeerConnection and video source/track
    /// so the encoder emits a fresh keyframe.
    ///
    /// Retries with exponential backoff until the 2-minute cap is reached,
    /// after which only a manual Reconnect button can restart.
    public fun attemptReconnect() {
        if (state == SessionState.CLOSING) {
            Log.d(TAG, "attemptReconnect ignored — state=$state")
            return
        }
        // If we've been retrying for more than 2 minutes, stop auto-retrying.
        if (reconnectStartTimeMs > 0 &&
            System.currentTimeMillis() - reconnectStartTimeMs > MAX_RECONNECT_TOTAL_MS
        ) {
            Log.i(TAG, "Reconnect budget (2 min) exhausted — waiting for manual Reconnect")
            stopReconnectTimer()
            return
        }
        if (reconnectStartTimeMs == 0L) {
            reconnectStartTimeMs = System.currentTimeMillis()
        }
        reconnectAttempts++
        val backoffMs = minOf(
            RECONNECT_BASE_INTERVAL_MS * (1L shl (reconnectAttempts - 1)),
            MAX_RECONNECT_INTERVAL_MS
        )
        Log.i(TAG, "Reconnect attempt $reconnectAttempts (backoff ${backoffMs}ms)")
        state = SessionState.CONNECTING

        // Re-establish TLS before sending the offer. The old socket may be
        // dead after Wi-Fi went down; a dead socket silently drops the offer.
        val oldClient = tlsClient
        tlsClient = null
        oldClient?.stopReceiving()
        oldClient?.close()
        if (!connectTls()) {
            Log.e(TAG, "Reconnect TLS failed — retrying with backoff")
            state = SessionState.IDLE
            startReconnectTimer(backoffMs)
            return
        }

        startPeerConnection()
        // Stop the running capturer before re-binding to the new source.
        // Prevents nativeAdaptFrame from pushing frames into a disposed source.
        capturer?.stopCapture()
        capturer?.let { c ->
            c.initialize(surfaceTextureHelper!!, context, videoSource!!.getCapturerObserver())
            c.startCapture(captureWidth, captureHeight, 60)
        }
        sendOffer()
    }

    /// Update the Mac's host/port used for reconnection (e.g. after re-discovery).
    public fun updateHostPort(newHost: String, newPort: Int) {
        host = newHost
        port = newPort
        Log.d(TAG, "Updated reconnect target to $host:$port")
    }

    private fun sendSessionStopped(reason: String) {
        val payload = JSONObject()
            .put("type", "session_stopped")
            .put("version", 1)
            .put("device_id", myDeviceId)
            .put("session_id", sessionId)
            .put("reason", reason)
        sendText(payload.toString())
    }

    private fun startPeerConnection() {
        Log.d(TAG, "startPeerConnection() thread=${Thread.currentThread().name} gen=$pcGeneration")

        // EglBase: kept alive across reconnects; released only on final stop.
        if (eglBase == null) {
            Log.d(TAG, "Creating EglBase thread=${Thread.currentThread().name}")
            eglBase = EglBase.create()
            encoderFactory = HardwareVideoEncoderFactory(eglBase!!.eglBaseContext, true, true)
        }

        // PeerConnectionFactory: kept alive across reconnects.
        if (peerConnectionFactory == null) {
            if (!factoryInitialized) {
                PeerConnectionFactory.initialize(
                    org.webrtc.PeerConnectionFactory.InitializationOptions.builder(context)
                        .createInitializationOptions()
                )
                factoryInitialized = true
            }
            Log.d(TAG, "Creating PeerConnectionFactory thread=${Thread.currentThread().name}")
            peerConnectionFactory = PeerConnectionFactory.builder()
                .setVideoEncoderFactory(encoderFactory!!)
                .setVideoDecoderFactory(org.webrtc.DefaultVideoDecoderFactory(eglBase!!.eglBaseContext))
                .createPeerConnectionFactory()
        }

        // Increment generation: old callbacks are now stale.
        pcGeneration++
        val myGeneration = pcGeneration
        Log.d(TAG, "Creating PeerConnection generation=$myGeneration thread=${Thread.currentThread().name}")

        val config = PeerConnection.RTCConfiguration(emptyList())
        val pcConstraints = MediaConstraints().apply {
            addMandatory("OfferToReceiveAudio", "false")
            addMandatory("OfferToReceiveVideo", "true")
        }

        val newPc = peerConnectionFactory!!.createPeerConnection(
            config,
            pcConstraints,
            object : PeerConnection.Observer {
                override fun onSignalingChange(p0: PeerConnection.SignalingState) {}
                override fun onIceConnectionChange(p0: PeerConnection.IceConnectionState) {
                    if (p0 == PeerConnection.IceConnectionState.FAILED ||
                        p0 == PeerConnection.IceConnectionState.DISCONNECTED ||
                        p0 == PeerConnection.IceConnectionState.CLOSED
                    ) {
                        Log.d(TAG, "ICE $p0 on signaling thread=${Thread.currentThread().name} gen=$myGeneration")
                        executor.execute {
                            onIceLost(myGeneration)
                        }
                    }
                }
                override fun onIceConnectionReceivingChange(p0: Boolean) {}
                override fun onIceGatheringChange(p0: PeerConnection.IceGatheringState) {}
                override fun onIceCandidate(p0: IceCandidate) {
                    executor.execute {
                        if (myGeneration != pcGeneration) {
                            Log.d(TAG, "Ignoring stale ICE candidate gen=$myGeneration current=$pcGeneration")
                            return@execute
                        }
                        sendIceCandidate(p0)
                    }
                }
                override fun onIceCandidatesRemoved(p0: Array<IceCandidate>) {}
                override fun onAddStream(p0: org.webrtc.MediaStream) {}
                override fun onRemoveStream(p0: org.webrtc.MediaStream) {}
                override fun onDataChannel(p0: org.webrtc.DataChannel) {}
                override fun onRenegotiationNeeded() {}
            }
        )

        peerConnection = newPc

        // Video source and track: always recreated on reconnect so the new
        // encoder emits a fresh keyframe on its first frame. PeerConnectionFactory
        // is kept alive; only source/track are disposed and replaced.
        val oldSource = videoSource
        val oldTrack = videoTrack
        videoSource = peerConnectionFactory!!.createVideoSource(true)
        videoTrack = peerConnectionFactory!!.createVideoTrack("android_video", videoSource!!)
        oldSource?.dispose()
        oldTrack?.dispose()
        val sender = peerConnection!!.addTrack(videoTrack!!, listOf("android_stream"))

        // Configure encoder: up to 2160p, 60 FPS, 4–12 Mbps
        configureSender(sender)
    }

    private fun configureSender(sender: org.webrtc.RtpSender) {
        val params = sender.parameters
        if (params.encodings.isNotEmpty()) {
            val enc = params.encodings[0]
            enc.maxBitrateBps = 12_000_000
            enc.minBitrateBps = 4_000_000
            enc.maxFramerate = 60
            sender.setParameters(params)
        }
        Log.d(TAG, "Sender configured: minBitrate=4Mbps maxBitrate=12Mbps maxFramerate=60fps thread=${Thread.currentThread().name}")
    }

    private fun startCapture(resultCode: Int, resultData: android.content.Intent) {
        val (width, height) = currentCaptureSize()
        captureWidth = width
        captureHeight = height
        val fps = 60
        val projectionCallback = object : MediaProjection.Callback() {
            override fun onStop() {
                Log.i(TAG, "MediaProjection stopped by system thread=${Thread.currentThread().name}")
                stop()
            }
        }
        val screenCapturer = ScreenCapturerAndroid(resultData, projectionCallback)
        val textureHelper = SurfaceTextureHelper.create("ShareCapture", eglBase!!.eglBaseContext)
        capturer = screenCapturer
        surfaceTextureHelper = textureHelper
        screenCapturer.initialize(textureHelper, context, videoSource!!.getCapturerObserver())
        screenCapturer.startCapture(width, height, fps)
        Log.d(TAG, "Capture started at ${width}x${height} @ ${fps}fps thread=${Thread.currentThread().name}")
        registerDisplayListener()
    }

    private fun currentCaptureSize(): Pair<Int, Int> {
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
            .defaultDisplay.getRealMetrics(metrics)
        var width = metrics.widthPixels
        var height = metrics.heightPixels
        if (width <= 0 || height <= 0) {
            val fallback = context.resources.displayMetrics
            width = fallback.widthPixels
            height = fallback.heightPixels
        }
        val scale = minOf(1f, 2160f / maxOf(width, height).toFloat())
        width = ((width * scale).toInt() / 2 * 2).coerceAtLeast(2)
        height = ((height * scale).toInt() / 2 * 2).coerceAtLeast(2)
        return width to height
    }

    private fun registerDisplayListener() {
        val dm = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) {}
            override fun onDisplayRemoved(displayId: Int) {}
            override fun onDisplayChanged(displayId: Int) {
                if (displayId != Display.DEFAULT_DISPLAY) return
                executor.execute { updateCaptureFormatForRotation() }
            }
        }
        dm.registerDisplayListener(listener, Handler(Looper.getMainLooper()))
        displayManager = dm
        displayListener = listener
    }

    private fun updateCaptureFormatForRotation() {
        if (state == SessionState.CLOSING) return
        val (width, height) = currentCaptureSize()
        if (width == captureWidth && height == captureHeight) return
        captureWidth = width
        captureHeight = height
        Log.d(TAG, "Display rotated: capture resized to ${width}x${height}")
        capturer?.changeCaptureFormat(width, height, 60)
    }

    private fun beginSession(): Boolean {
        sessionId = java.util.UUID.randomUUID().toString().substring(0, 16)
        return connectTls()
    }

    private fun sendOffer() {
        Log.d(TAG, "sendOffer() thread=${Thread.currentThread().name} gen=$pcGeneration")
        val sdpConstraints = MediaConstraints().apply {
            addMandatory("OfferToReceiveAudio", "false")
            addMandatory("OfferToReceiveVideo", "true")
        }
        val sdpObserver = object : org.webrtc.SdpObserver {
            override fun onCreateSuccess(sdp: SessionDescription) {
                executor.execute {
                    if (pcGeneration != pcGeneration) return@execute
                    peerConnection!!.setLocalDescription(this, sdp)
                    val payload = JSONObject()
                        .put("type", "session_offer")
                        .put("version", 1)
                        .put("device_id", myDeviceId)
                        .put("session_id", sessionId)
                        .put("direction", "android_to_mac")
                        .put("sdp", sdp.description)
                    sendText(payload.toString())
                }
            }
            override fun onCreateFailure(error: String?) {
                Log.e(TAG, "Create offer failed: $error")
                stop()
            }
            override fun onSetSuccess() {}
            override fun onSetFailure(error: String?) {
                Log.e(TAG, "Set local description failed: $error")
                stop()
            }
        }
        peerConnection!!.createOffer(sdpObserver, sdpConstraints)
    }

    private fun sendIceCandidate(candidate: IceCandidate) {
        val payload = JSONObject()
            .put("type", "ice_candidate")
            .put("version", 1)
            .put("device_id", myDeviceId)
            .put("session_id", sessionId)
            .put("candidate", candidate.sdp)
            .put("sdp_mid", candidate.sdpMid ?: "")
            .put("sdp_mline_index", candidate.sdpMLineIndex)
        sendText(payload.toString())
    }

    private fun sendText(text: String) {
        try {
            tlsClient?.sendText(text)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to send signaling message", e)
        }
    }

    fun onSignalingMessage(json: String) {
        executor.execute {
            try {
                val obj = JSONObject(json)
                val type = obj.getString("type")
                when (type) {
                    "session_answer" -> onAnswer(obj)
                    "ice_candidate" -> onIceCandidate(obj)
                    "session_started" -> onSessionStarted(obj)
                    "session_stopped" -> {
                        val reason = obj.getString("reason")
                        Log.i(TAG, "Session stopped by peer: $reason")
                        stop()
                    }
                    "connection_failed" -> {
                        val code = obj.optString("code", "internal_error")
                        val message = obj.optString("message", "Connection failed")
                        Log.e(TAG, "Connection failed: $code $message")
                        stop()
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to parse signaling message", e)
            }
        }
    }

    private fun onAnswer(obj: JSONObject) {
        val sdp = obj.getString("sdp")
        val sessionDescription = SessionDescription(SessionDescription.Type.fromCanonicalForm("answer"), sdp)
        val currentGen = pcGeneration
        executor.execute {
            if (currentGen != pcGeneration) {
                Log.d(TAG, "Ignoring stale answer gen=$currentGen current=$pcGeneration")
                return@execute
            }
            peerConnection?.setRemoteDescription(object : SdpObserver {
                override fun onCreateSuccess(p0: SessionDescription) {}
                override fun onCreateFailure(p0: String?) {}
                override fun onSetSuccess() {
                    executor.execute {
                        if (currentGen != pcGeneration) return@execute
                        remoteDescriptionSet = true
                        pendingRemoteCandidates.forEach { peerConnection?.addIceCandidate(it) }
                        pendingRemoteCandidates.clear()
                        state = SessionState.LIVE
                        wasSharingBeforeLoss = true
                        Log.d(TAG, "Answer applied — state=LIVE thread=${Thread.currentThread().name}")
                    }
                }
                override fun onSetFailure(p0: String?) {
                    Log.e(TAG, "Set remote description failed: $p0")
                    stop()
                }
            }, sessionDescription)
        }
    }

    private fun onIceCandidate(obj: JSONObject) {
        val candidate = obj.getString("candidate")
        val sdpMid = if (obj.isNull("sdp_mid")) "" else obj.optString("sdp_mid", "")
        val sdpMLineIndex = obj.optInt("sdp_mline_index", 0)
        val iceCandidate = IceCandidate(sdpMid, sdpMLineIndex, candidate)
        executor.execute {
            if (pcGeneration != pcGeneration) return@execute
            if (remoteDescriptionSet) {
                peerConnection?.addIceCandidate(iceCandidate)
            } else {
                pendingRemoteCandidates.add(iceCandidate)
            }
        }
    }

    private fun onSessionStarted(obj: JSONObject) {
        Log.d(TAG, "Session started by peer")
    }

    private fun MediaConstraints.addMandatory(key: String, value: String) {
        mandatory.add(org.webrtc.MediaConstraints.KeyValuePair(key, value))
    }

    private fun tearDown() {
        Log.d(TAG, "tearDown() thread=${Thread.currentThread().name} state=$state")
        wasSharingBeforeLoss = false
        stopStats()

        displayListener?.let { displayManager?.unregisterDisplayListener(it) }
        displayListener = null
        displayManager = null

        // 1. Stop capturer first
        val screenCapturer = capturer
        capturer = null
        screenCapturer?.stopCapture()
        screenCapturer?.dispose()

        // 2. Close then dispose PeerConnection
        val pc = peerConnection
        peerConnection = null
        if (pc != null) {
            Log.d(TAG, "Closing PeerConnection in tearDown thread=${Thread.currentThread().name}")
            pc.close()
            Log.d(TAG, "Disposing PeerConnection in tearDown thread=${Thread.currentThread().name}")
            pc.dispose()
        }

        // 3. Dispose texture helper
        val tex = surfaceTextureHelper
        surfaceTextureHelper = null
        tex?.dispose()

        // 4. Dispose video source and track (only on final stop)
        val vs = videoSource
        videoSource = null
        vs?.dispose()
        val vt = videoTrack
        videoTrack = null
        vt?.dispose()

        // 5. Dispose factory (only on final stop)
        val factory = peerConnectionFactory
        peerConnectionFactory = null
        if (factory != null) {
            Log.d(TAG, "Disposing PeerConnectionFactory thread=${Thread.currentThread().name}")
            factory.dispose()
        }

        // 6. Release EglBase (only on final stop)
        val egl = eglBase
        eglBase = null
        egl?.release()

        // 7. Close TLS
        val client = tlsClient
        tlsClient = null
        client?.stopReceiving()
        client?.close()

        // 8. Shutdown executors (only on final teardown)
        statsFuture?.cancel(false)
        statsFuture = null
        scheduler.shutdown()
        executor.shutdown()

        // 9. Invoke stop callback on main thread
        val callback = onStopped
        onStopped = null
        if (callback != null) {
            Handler(Looper.getMainLooper()).post(callback)
        }

        state = SessionState.IDLE
        Log.d(TAG, "tearDown() complete — state=IDLE thread=${Thread.currentThread().name}")
    }

    private fun connectTls(): Boolean {
        val client = PinnedTlsClient.createWithClientCert(
            pinnedFingerprintSha256.takeIf { it.isNotBlank() },
            keyManagers,
        )
        tlsClient = client
        client.setReceiveCallback { text ->
            onSignalingMessage(text)
        }
        return try {
            Log.d(TAG, "TLS connecting to $host:$port thread=${Thread.currentThread().name}")
            client.connect(host, port)
            client.startReceiving()
            true
        } catch (e: Exception) {
            Log.e(TAG, "TLS connect failed", e)
            client.stopReceiving()
            client.close()
            tlsClient = null
            false
        }
    }

    // ---- Stats collection for debug overlay ----

    private fun startStats() {
        stopStats()
        statsFuture = scheduler.scheduleAtFixedRate({
            executor.execute {
                if (state == SessionState.CLOSING || state == SessionState.IDLE || peerConnection == null) {
                    return@execute
                }
                val gen = pcGeneration
                peerConnection?.getStats(object : RTCStatsCollectorCallback {
                    override fun onStatsDelivered(reports: RTCStatsReport) {
                        executor.execute {
                            if (gen != pcGeneration) {
                                Log.d(TAG, "Ignoring stale stats gen=$gen current=$pcGeneration")
                                return@execute
                            }
                            updateStats(reports)
                        }
                    }
                })
            }
        }, 0, 1000, TimeUnit.MILLISECONDS)
    }

    private fun stopStats() {
        statsFuture?.cancel(false)
        statsFuture = null
    }

    private fun updateStats(reports: RTCStatsReport) {
        val nowMs = System.currentTimeMillis()
        var bytesSent: Long = 0
        var framesEncoded: Int = 0
        var rttMs: Int = 0

        val statsMap = reports.getStatsMap()
        for ((_, stat) in statsMap) {
            val type = stat.getType()
            val members = stat.getMembers()
            when (type) {
                "outbound-rtp" -> {
                    bytesSent += (members["bytesSent"] as? Number)?.toLong() ?: 0L
                    framesEncoded += (members["framesEncoded"] as? Number)?.toInt() ?: 0
                }
                "candidate-pair" -> {
                    val rtt = (members["currentRoundTripTime"] as? Number)?.toDouble() ?: 0.0
                    if (rtt > 0) rttMs = rtt.toInt()
                }
            }
        }

        val timeDeltaMs = nowMs - lastStatsTimeMs
        var bitrateMbps = 0.0
        var fps = 0.0
        if (lastStatsTimeMs > 0 && timeDeltaMs > 0) {
            val seconds = timeDeltaMs / 1000.0
            val bytesDelta = bytesSent - lastBytesSent
            val framesDelta = framesEncoded - lastFramesEncoded
            if (bytesDelta > 0) {
                bitrateMbps = (bytesDelta * 8.0 / 1_000_000.0) / seconds
            }
            if (framesDelta > 0) {
                fps = framesDelta / seconds
            }
        }
        lastBytesSent = bytesSent
        lastFramesEncoded = framesEncoded
        lastStatsTimeMs = nowMs

        val stats = DebugStats(
            fps = fps.toInt(),
            bitrateMbps = bitrateMbps,
            rttMs = rttMs,
            framesPerSecond = fps.toInt(),
        )
        onStats?.invoke(stats)
    }
}
