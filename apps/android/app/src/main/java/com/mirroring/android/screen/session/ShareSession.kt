package com.mirroring.android.screen.session

import android.content.Context
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import org.json.JSONObject
import org.webrtc.CapturerObserver
import org.webrtc.EglBase
import org.webrtc.HardwareVideoEncoderFactory
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.VideoSource
import org.webrtc.VideoTrack
import com.mirroring.android.network.PinnedTlsClient
import javax.net.ssl.KeyManager

class ShareSession private constructor(
    private val context: Context,
    private val mediaProjectionManager: MediaProjectionManager,
    private val pinnedFingerprintSha256: String,
    private val keyManagers: Array<KeyManager>,
    private val host: String,
    private val port: Int,
    private val macDeviceId: String,
    private val myDeviceId: String,
    private val myDeviceName: String,
) : CapturerObserver {

    companion object {
        const val TAG = "ShareSession"
        private var instance: ShareSession? = null

        fun start(
            context: Context,
            mediaProjectionManager: MediaProjectionManager,
            resultCode: Int,
            resultData: android.content.Intent,
            pinnedFingerprintSha256: String,
            keyManagers: Array<KeyManager>,
            host: String,
            port: Int,
            macDeviceId: String,
            myDeviceId: String,
            myDeviceName: String,
            onStopped: (() -> Unit)?
        ) {
            stopExisting()
            instance = ShareSession(
                context, mediaProjectionManager, pinnedFingerprintSha256, keyManagers,
                host, port, macDeviceId, myDeviceId, myDeviceName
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
    }

    private val workerThread = HandlerThread("ShareSession").apply { start() }
    private val worker = Handler(workerThread.looper)

    private var capturer: MediaProjectionVideoCapturer? = null
    private var eglBase: EglBase? = null
    private var encoderFactory: org.webrtc.VideoEncoderFactory? = null
    private var peerConnectionFactory: PeerConnectionFactory? = null
    private var peerConnection: PeerConnection? = null
    private var videoSource: VideoSource? = null
    private var videoTrack: VideoTrack? = null

    private var tlsClient: PinnedTlsClient? = null
    private var sessionId: String? = null

    private var onStopped: (() -> Unit)? = null

    fun start(
        resultCode: Int,
        resultData: android.content.Intent,
        onStopped: (() -> Unit)?
    ) {
        this.onStopped = onStopped
        worker.post {
            try {
                startPeerConnection()
                startCapture(resultCode, resultData)
                sendOffer()
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start share session", e)
                stop()
            }
        }
    }

    fun stop() {
        worker.post {
            tearDown()
        }
    }

    private fun startPeerConnection() {
        eglBase = EglBase.create()
        encoderFactory = HardwareVideoEncoderFactory(eglBase!!.eglBaseContext, true, true)

        PeerConnectionFactory.initialize(
            org.webrtc.PeerConnectionFactory.InitializationOptions.builder(context)
                .createInitializationOptions()
        )
        peerConnectionFactory = PeerConnectionFactory.builder()
            .setVideoEncoderFactory(encoderFactory!!)
            .setVideoDecoderFactory(org.webrtc.DefaultVideoDecoderFactory(eglBase!!.eglBaseContext))
            .createPeerConnectionFactory()

        val config = org.webrtc.PeerConnection.RTCConfiguration(null)
        val pcConstraints = MediaConstraints().apply {
            addMandatory("OfferToReceiveAudio", "false")
            addMandatory("OfferToReceiveVideo", "true")
        }

        peerConnection = peerConnectionFactory!!.createPeerConnection(
            config,
            pcConstraints,
            object : PeerConnection.Observer {
                override fun onSignalingChange(p0: PeerConnection.SignalingState) {}
                override fun onIceConnectionChange(p0: PeerConnection.IceConnectionState) {
                    if (p0 == PeerConnection.IceConnectionState.DISCONNECTED) {
                        stop()
                    }
                }
                override fun onIceConnectionReceivingChange(p0: Boolean) {}
                override fun onIceGatheringChange(p0: PeerConnection.IceGatheringState) {}
                override fun onIceCandidate(p0: org.webrtc.IceCandidate) {
                    sendIceCandidate(p0)
                }
                override fun onIceCandidatesRemoved(p0: Array<org.webrtc.IceCandidate>) {}
                override fun onAddStream(p0: MediaStream) {}
                override fun onRemoveStream(p0: MediaStream) {}
                override fun onDataChannel(p0: org.webrtc.DataChannel) {}
                override fun onRenegotiationNeeded() {}
            }
        )

        videoSource = peerConnectionFactory!!.createVideoSource(true)
        videoTrack = peerConnectionFactory!!.createVideoTrack("android_video", videoSource!!)
        val stream = peerConnectionFactory!!.createLocalMediaStream("android_stream")
        stream.addTrack(videoTrack!!)
        peerConnection!!.addStream(stream)
    }

    private fun startCapture(resultCode: Int, resultData: android.content.Intent) {
        val width = 1280
        val height = 720
        val fps = 30
        capturer = MediaProjectionVideoCapturer(mediaProjectionManager, width, height, fps)
        val capturerObserver = videoSource!!.getCapturerObserver()
        val started = capturer!!.start(resultCode, resultData, capturerObserver, true)
        if (!started) throw IllegalStateException("MediaProjection capture failed to start")
    }

    private fun sendOffer() {
        val sdpConstraints = MediaConstraints().apply {
            addMandatory("OfferToReceiveAudio", "false")
            addMandatory("OfferToReceiveVideo", "true")
        }
        val sdpObserver = object : org.webrtc.SdpObserver {
            override fun onCreateSuccess(sdp: SessionDescription) {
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

    private fun sendIceCandidate(candidate: org.webrtc.IceCandidate) {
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
        tlsClient?.sendText(text)
    }

    fun onSignalingMessage(json: String) {
        worker.post {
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
        peerConnection?.setRemoteDescription(object : org.webrtc.SdpObserver {
            override fun onCreateSuccess(p0: SessionDescription) {}
            override fun onCreateFailure(p0: String?) {}
            override fun onSetSuccess() {}
            override fun onSetFailure(p0: String?) {
                Log.e(TAG, "Set remote description failed")
                stop()
            }
        }, sessionDescription)
    }

    private fun onIceCandidate(obj: JSONObject) {
        val candidate = obj.getString("candidate")
        val sdpMid = obj.optString("sdpMid", "")
        val sdpMLineIndex = obj.getInt("sdp_mline_index")
        val iceCandidate = org.webrtc.IceCandidate(sdpMid, sdpMLineIndex, candidate)
        peerConnection?.addIceCandidate(iceCandidate)
    }

    private fun onSessionStarted(obj: JSONObject) {
        Log.i(TAG, "Session started by peer")
    }

    private fun MediaConstraints.addMandatory(key: String, value: String) {
        mandatory.add(org.webrtc.MediaConstraints.KeyValuePair(key, value))
    }

    private fun tearDown() {
        tlsClient?.stopReceiving()
        tlsClient?.close()
        tlsClient = null

        peerConnection?.close()
        peerConnection = null

        videoTrack?.dispose()
        videoTrack = null

        videoSource?.dispose()
        videoSource = null

        peerConnectionFactory?.dispose()
        peerConnectionFactory = null

        encoderFactory = null
        eglBase?.release()
        eglBase = null

        capturer?.stop()
        capturer = null

        workerThread.quitSafely()
        onStopped?.invoke()
    }

    override fun onCapturerStarted(success: Boolean) {
        Log.i(TAG, "Capturer started: $success")
        if (success) {
            sessionId = java.util.UUID.randomUUID().toString().substring(0, 16)
            connectTls()
        } else {
            stop()
        }
    }

    override fun onCapturerStopped() {
        Log.i(TAG, "Capturer stopped")
        stop()
    }

    override fun onFrameCaptured(frame: org.webrtc.VideoFrame) {
        frame.release()
    }

    private fun connectTls() {
        tlsClient = PinnedTlsClient.createWithClientCert(pinnedFingerprintSha256, keyManagers)
        tlsClient!!.setReceiveCallback { text ->
            onSignalingMessage(text)
        }
        try {
            tlsClient!!.connect(host, port)
            tlsClient!!.startReceiving()
        } catch (e: Exception) {
            Log.e(TAG, "TLS connect failed", e)
            stop()
        }
    }
}
