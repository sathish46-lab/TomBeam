package com.mirroring.android.media

import android.util.Log
import com.mirroring.android.network.PinTrustManager
import com.mirroring.android.network.createPinnedTlsSocket
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.InputStream
import java.net.ServerSocket
import java.net.SocketTimeoutException
import java.util.ArrayDeque
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.KeyManager

/// Multiplexed binary media/control socket over mutual TLS on TCP.
///
/// The Android client pins the Mac certificate, presents its Android Keystore
/// client certificate, and sends the single-use media authorization line before
/// any media framing:
///   MRM1 <session_id> <token>\n
/// The Mac replies with `MRM1 OK\n` only after verifying the peer certificate,
/// session id and single-use token.
///
/// Frame formats (all multibyte big-endian):
///   0x05 video frame (Android -> Mac): [0x05][4-byte payloadLen][8-byte timestampUs]
///       [1-byte flags (bit0 keyframe)][2-byte nalCount]
///       repeated nalCount: [4-byte nalLen][NAL bytes]
///   0x06 audio frame (Android -> Mac): [0x06][4-byte payloadLen][8-byte timestampUs][AAC access unit]
///   0x07 audio config (Android -> Mac): [0x07][4-byte payloadLen][AudioSpecificConfig bytes]
///   0x01 video NAL   (Android -> Mac legacy): [0x01][4-byte length][NAL bytes]
///   0x02 control     (Mac   -> Android): [0x02][2-byte maxEdge][2-byte bitrateMbps][2-byte fps]
///
/// Video frames are enqueued without blocking capture. A bounded queue keeps
/// the newest frames and drops stale ones, requesting a sync frame after drops.
/// SO_SNDBUF is sized to fit high-bitrate frames and the Wi-Fi bandwidth-delay product.
class TcpMediaTransport(
    private val host: String,
    private val port: Int,
    private val pinnedFingerprintSha256: String,
    private val keyManagers: Array<KeyManager>,
    private val sessionId: String,
    private val token: String,
    private val connectTimeoutMs: Int = CONNECT_TIMEOUT_MS,
    private val sendBufferSize: Int = 256 * 1024,
) : MediaTransport {
    companion object {
        const val TAG = "TcpMediaTransport"
        const val TYPE_VIDEO = 0x01
        const val TYPE_CONTROL = 0x02
        const val TYPE_PING = 0x03
        const val TYPE_PONG = 0x04
        const val TYPE_VIDEO_FRAME = 0x05
        const val TYPE_AUDIO_FRAME = 0x06
        const val TYPE_AUDIO_CONFIG = 0x07
        const val MAX_NAL_LEN = 4_000_000
        const val MAX_FRAME_PAYLOAD = 16_000_000
        const val MAX_AUDIO_PAYLOAD = 64 * 1024
        const val CONNECT_TIMEOUT_MS = 10_000
        const val READ_TIMEOUT_MS = 2_000
        const val MAX_QUEUED_FRAMES = 1
        const val MAX_QUEUED_AUDIO = 24
        const val DROP_SYNC_INTERVAL_MS = 500L

        fun readLong(bytes: ByteArray, offset: Int = 0): Long {
            var value: Long = 0
            for (i in 0 until 8) {
                value = (value shl 8) or (bytes[offset + i].toLong() and 0xFF)
            }
            return value
        }

        fun writeLong(bytes: ByteArray, offset: Int, value: Long) {
            for (i in 7 downTo 0) {
                bytes[offset + (7 - i)] = ((value ushr (i * 8)) and 0xFF).toByte()
            }
        }
    }

    private val lock = Any()
    private val writeLock = Any()
    private val queueLock = Object()
    private class QueuedFrame(
        val timestampUs: Long,
        val keyframe: Boolean,
        val nals: List<ByteArray>,
    )
    private class QueuedAudio(
        val timestampUs: Long,
        val data: ByteArray,
        val isConfig: Boolean,
    )
    private val frameQueue = ArrayDeque<QueuedFrame>()
    private val audioQueue = ArrayDeque<QueuedAudio>()
    private var preferAudio = false

    @Volatile private var socket: javax.net.ssl.SSLSocket? = null
    @Volatile private var out: DataOutputStream? = null
    @Volatile private var inStream: DataInputStream? = null
    @Volatile private var running = false
    @Volatile private var receiverThread: Thread? = null
    @Volatile private var senderThread: Thread? = null
    @Volatile private var lastDropSyncMs = 0L
    @Volatile override var bytesSent: Long = 0
    @Volatile override var framesSent: Long = 0
    private val droppedFrameCount = AtomicLong()
    private val discardedFrameCount = AtomicLong()
    private val audioDroppedCount = AtomicLong()
    @Volatile private var audioFramesSentCount = 0L
    override val framesDropped: Long get() = droppedFrameCount.get()
    override val framesDiscarded: Long get() = discardedFrameCount.get()
    override val audioFramesSent: Long get() = audioFramesSentCount
    override val audioFramesDropped: Long get() = audioDroppedCount.get()

    /// Milliseconds spent blocked waiting for the send queue (writer side).
    /// Updated on every sendNals enqueue and sendLoop dequeue.
    @Volatile override var queueWaitMsTotal: Long = 0
    /// Milliseconds spent blocked on output write (write() call).
    /// Updated on every flush in sendLoop.
    @Volatile override var writeBlockMsTotal: Long = 0

    /// True if the last enqueued frame was a keyframe (IDR).
    @Volatile private var lastFrameWasKeyframe = false
    /// When true, discard all non-key frames until the next keyframe arrives.
    @Volatile private var discardNonKeyFrames = false
    /// Last time a keyframe request was sent (rate-limited, ms).
    @Volatile private var lastKeyframeRequestMs = 0L

    var onVideoNal: ((ByteArray) -> Unit)? = null
    override var onControl: ((Int /*maxEdge*/, Int /*bitrateMbps*/, Int /*fps*/) -> Unit)? = null
    override var onPong: ((ByteArray) -> Unit)? = null
    override var onStaleFrameDropped: (() -> Unit)? = null
    /// Invoked when the adaptive bitrate controller should lower the bitrate.
    /// Carries the suggested new bitrate in bps.
    override var onBitrateDown: ((Int) -> Unit)? = null
    /// Invoked when the adaptive bitrate controller should raise the bitrate.
    /// Carries the suggested new bitrate in bps.
    override var onBitrateUp: ((Int) -> Unit)? = null

    override fun connect(): Boolean {
        close()
        if (pinnedFingerprintSha256.isBlank()) {
            Log.w(TAG, "Refusing media connection without a pinned Mac certificate")
            return false
        }
        if (sessionId.isEmpty() || token.length !in 32..256) {
            Log.w(TAG, "Refusing media connection without a valid session token")
            return false
        }
        return try {
            val manager = PinTrustManager(pinnedFingerprintSha256)
            val ssl = createPinnedTlsSocket(
                host = host,
                port = port,
                trustManager = manager,
                keyManagers = keyManagers,
                connectTimeoutMs = connectTimeoutMs,
                readTimeoutMs = connectTimeoutMs,
                onTlsClientCreated = {
                    Log.i(TAG, "MEDIA_STEP 4/8 TLS client created (pin=${pinnedFingerprintSha256.take(8)})")
                },
                onConnectStarted = {
                    Log.i(TAG, "MEDIA_STEP 5/8 connect started to $host:$port")
                },
                onHandshakeDone = {
                    Log.i(TAG, "MEDIA_STEP 6/8 TLS handshake done")
                },
            )
            ssl.setSendBufferSize(sendBufferSize)
            Log.i(TAG, "SO_SNDBUF set to $sendBufferSize bytes on $host:$port")
            val input = DataInputStream(ssl.inputStream)
            val output = DataOutputStream(ssl.outputStream)
            output.write("MRM1 $sessionId $token\n".toByteArray(Charsets.UTF_8))
            output.flush()
            Log.i(TAG, "MEDIA_STEP 7/8 token sent session=$sessionId")
            val ack = readLine(input, 32)
            if (ack != "MRM1 OK") {
                throw IllegalStateException("media authorization rejected")
            }
            Log.i(TAG, "MEDIA_STEP 8/8 token accepted session=$sessionId")
            ssl.soTimeout = READ_TIMEOUT_MS
            synchronized(lock) {
                socket = ssl
                out = output
                inStream = input
                running = true
            }
            synchronized(queueLock) {
                frameQueue.clear()
                audioQueue.clear()
                preferAudio = false
                lastDropSyncMs = 0L
                audioFramesSentCount = 0L
                audioDroppedCount.set(0L)
                queueLock.notifyAll()
            }
            val sender = Thread({ sendLoop() }, "TcpMediaSender").apply {
                isDaemon = true
                start()
            }
            senderThread = sender
            val receiver = Thread({ receiveLoop(ssl, input) }, "TcpMediaReceiver").apply {
                isDaemon = true
                start()
            }
            receiverThread = receiver
            Log.d(TAG, "Connected to $host:$port over mTLS (pin verified)")
            true
        } catch (e: Exception) {
            Log.e(TAG, "mTLS media connect failed: ${e.javaClass.simpleName}: ${e.message}", e)
            close()
            false
        }
    }

    private fun sendLoop() {
        while (running) {
            val frame: QueuedFrame?
            val audio: QueuedAudio?
            synchronized(queueLock) {
                while (running && frameQueue.isEmpty() && audioQueue.isEmpty()) {
                    try {
                        queueLock.wait()
                    } catch (_: InterruptedException) {
                        return
                    }
                }
                if (!running) return
                if (!audioQueue.isEmpty() && (frameQueue.isEmpty() || preferAudio)) {
                    audio = audioQueue.removeFirst()
                    frame = null
                    preferAudio = false
                } else {
                    frame = frameQueue.removeFirst()
                    audio = null
                    preferAudio = true
                }
            }
            val output = out
            if (output == null) {
                close()
                return
            }
            if (audio != null) {
                if (!writeAudio(output, audio)) return
                continue
            }
            val currentFrame = frame ?: continue
            var payloadBytes = 11L
            for (nal in currentFrame.nals) payloadBytes += 4L + nal.size.toLong()
            if (payloadBytes > MAX_FRAME_PAYLOAD) {
                Log.w(TAG, "Dropping oversized video frame payload=$payloadBytes")
                droppedFrameCount.incrementAndGet()
                continue
            }
            var frameBytes = 0L
            val writeStartMs = System.nanoTime() / 1_000_000
            try {
                synchronized(writeLock) {
                    output.writeByte(TYPE_VIDEO_FRAME)
                    output.writeInt(payloadBytes.toInt())
                    output.writeLong(currentFrame.timestampUs)
                    output.writeByte(if (currentFrame.keyframe) 1 else 0)
                    output.writeShort(currentFrame.nals.size)
                    for (nal in currentFrame.nals) {
                        output.writeInt(nal.size)
                        output.write(nal)
                    }
                    output.flush()
                }
            } catch (e: Exception) {
                Log.w(TAG, "TLS media send failed: ${e.javaClass.simpleName}")
                close()
                return
            }
            val writeEndMs = System.nanoTime() / 1_000_000
            writeBlockMsTotal += writeEndMs - writeStartMs
            frameBytes = payloadBytes + 5
            bytesSent += frameBytes
            framesSent++
        }
    }

    private fun writeAudio(output: DataOutputStream, audio: QueuedAudio): Boolean {
        val payloadBytes = if (audio.isConfig) audio.data.size.toLong() else 8L + audio.data.size.toLong()
        if (payloadBytes <= 0 || payloadBytes > MAX_AUDIO_PAYLOAD) {
            Log.w(TAG, "Dropping invalid audio payload=$payloadBytes")
            return true
        }
        try {
            synchronized(writeLock) {
                if (audio.isConfig) {
                    output.writeByte(TYPE_AUDIO_CONFIG)
                    output.writeInt(payloadBytes.toInt())
                    output.write(audio.data)
                } else {
                    output.writeByte(TYPE_AUDIO_FRAME)
                    output.writeInt(payloadBytes.toInt())
                    output.writeLong(audio.timestampUs)
                    output.write(audio.data)
                }
                output.flush()
            }
        } catch (e: Exception) {
            Log.w(TAG, "TLS audio send failed: ${e.javaClass.simpleName}")
            close()
            return false
        }
        bytesSent += payloadBytes + 5
        audioFramesSentCount++
        return true
    }

    private fun receiveLoop(socket: javax.net.ssl.SSLSocket, input: DataInputStream) {
        val typeBuf = ByteArray(1)
        while (running) {
            try {
                input.readFully(typeBuf)
            } catch (e: SocketTimeoutException) {
                continue
            } catch (e: Exception) {
                if (running) Log.w(TAG, "TLS media read failed: ${e.javaClass.simpleName}")
                break
            }
            val type = typeBuf[0].toInt() and 0xFF
            when (type) {
                TYPE_VIDEO, TYPE_PING, TYPE_PONG -> {
                    val lenBuf = ByteArray(4)
                    input.readFully(lenBuf)
                    val len = ((lenBuf[0].toInt() and 0xFF) shl 24) or
                              ((lenBuf[1].toInt() and 0xFF) shl 16) or
                              ((lenBuf[2].toInt() and 0xFF) shl 8) or
                              (lenBuf[3].toInt() and 0xFF)
                    if (len <= 0 || len > MAX_NAL_LEN) {
                        Log.w(TAG, "Invalid payload length $len for type $type")
                        break
                    }
                    val payload = ByteArray(len)
                    input.readFully(payload)
                    when (type) {
                        TYPE_VIDEO -> onVideoNal?.invoke(payload)
                        TYPE_PING -> sendPong(payload)
                        TYPE_PONG -> onPong?.invoke(payload)
                    }
                }
                TYPE_CONTROL -> {
                    val ctrl = ByteArray(6)
                    input.readFully(ctrl)
                    val maxEdge = ((ctrl[0].toInt() and 0xFF) shl 8) or (ctrl[1].toInt() and 0xFF)
                    val bitrateMbps = ((ctrl[2].toInt() and 0xFF) shl 8) or (ctrl[3].toInt() and 0xFF)
                    val fps = ((ctrl[4].toInt() and 0xFF) shl 8) or (ctrl[5].toInt() and 0xFF)
                    Log.d(TAG, "Control maxEdge=$maxEdge bitrate=$bitrateMbps Mbps fps=$fps")
                    onControl?.invoke(maxEdge, bitrateMbps, fps)
                }
                else -> {
                    Log.w(TAG, "Unknown frame type $type")
                    break
                }
            }
        }
        running = false
        close()
    }

    /// Non-blocking enqueue. The newest frame is kept; stale queued frames are
    /// dropped. After a drop, non-key frames are discarded until the next
    /// keyframe arrives, and a keyframe is requested immediately (rate-limited).
    override fun sendNals(nals: List<ByteArray>, timestampUs: Long, keyframe: Boolean) {
        if (nals.isEmpty() || !running || out == null) return
        val validNals = nals.filter { it.isNotEmpty() }
        if (validNals.isEmpty() || validNals.size > 0xFFFF) return
        val enqueueStartMs = System.nanoTime() / 1_000_000
        var dropped = false
        var requestSync = false
        val nowMs = enqueueStartMs
        var isKeyframe = keyframe
        if (!isKeyframe) {
            // Detect if this frame contains a keyframe (NAL type 5 = IDR).
            for (nal in validNals) {
                if ((nal[0].toInt() and 0x1F) == 5) {
                    isKeyframe = true
                    break
                }
            }
        }
        synchronized(queueLock) {
            if (!running || out == null) return
            // Track how long the producer waited for queue space.
            queueWaitMsTotal += System.nanoTime() / 1_000_000 - enqueueStartMs
            while (frameQueue.size >= MAX_QUEUED_FRAMES) {
                frameQueue.removeFirst()
                dropped = true
                droppedFrameCount.incrementAndGet()
            }
            lastFrameWasKeyframe = isKeyframe
            if (discardNonKeyFrames && !isKeyframe) {
                // Discard non-key frames until the next keyframe.
                discardedFrameCount.incrementAndGet()
                return
            }
            if (isKeyframe) {
                discardNonKeyFrames = false
            }
            frameQueue.addLast(QueuedFrame(timestampUs, isKeyframe, validNals))
            if (dropped && (lastDropSyncMs == 0L || nowMs - lastDropSyncMs >= DROP_SYNC_INTERVAL_MS)) {
                lastDropSyncMs = nowMs
                requestSync = true
            }
            queueLock.notifyAll()
        }
        if (dropped) {
            discardNonKeyFrames = true
            // Request a keyframe immediately (rate-limited by DROP_SYNC_INTERVAL_MS).
            if (lastKeyframeRequestMs == 0L || nowMs - lastKeyframeRequestMs >= DROP_SYNC_INTERVAL_MS) {
                lastKeyframeRequestMs = nowMs
                requestSync = true
            }
        }
        if (requestSync) {
            try { onStaleFrameDropped?.invoke() } catch (_: Exception) {}
        }
    }

    override fun sendAudioConfig(config: ByteArray) {
        if (config.isEmpty() || config.size > MAX_AUDIO_PAYLOAD) return
        val copy = config.copyOf()
        synchronized(queueLock) {
            if (!running || out == null) return
            audioQueue.clear()
            audioQueue.addLast(QueuedAudio(0L, copy, isConfig = true))
            queueLock.notifyAll()
        }
    }

    override fun sendAudioFrame(accessUnit: ByteArray, timestampUs: Long) {
        if (accessUnit.isEmpty() || 8L + accessUnit.size > MAX_AUDIO_PAYLOAD) return
        val copy = accessUnit.copyOf()
        synchronized(queueLock) {
            if (!running || out == null) return
            if (audioQueue.size >= MAX_QUEUED_AUDIO) {
                val iterator = audioQueue.iterator()
                while (iterator.hasNext()) {
                    if (!iterator.next().isConfig) {
                        iterator.remove()
                        audioDroppedCount.incrementAndGet()
                        break
                    }
                }
                if (audioQueue.size >= MAX_QUEUED_AUDIO) return
            }
            audioQueue.addLast(QueuedAudio(timestampUs, copy, isConfig = false))
            queueLock.notifyAll()
        }
    }

    fun sendControl(maxEdge: Int, bitrateMbps: Int, fps: Int) {
        val output = out
        if (output == null || !running) return
        try {
            synchronized(writeLock) {
                output.writeByte(TYPE_CONTROL)
                output.writeShort(maxEdge)
                output.writeShort(bitrateMbps)
                output.writeShort(fps)
                output.flush()
            }
        } catch (e: Exception) {
            Log.w(TAG, "TLS control send failed: ${e.javaClass.simpleName}")
            close()
        }
    }

    /// Send a 0x03 ping with an 8-byte big-endian wall-clock timestamp.
    override fun sendPing(nowMs: Long): Boolean {
        val output = out
        if (output == null || !running) return false
        return try {
            synchronized(writeLock) {
                output.writeByte(TYPE_PING)
                output.writeInt(8)
                writeLong(output, nowMs)
                output.flush()
            }
            true
        } catch (e: Exception) {
            Log.w(TAG, "TLS ping send failed: ${e.javaClass.simpleName}")
            close()
            false
        }
    }

    /// Reply to a ping with a 0x04 pong echoing the timestamp payload.
    private fun sendPong(payload: ByteArray) {
        val output = out
        if (output == null || !running) return
        try {
            synchronized(writeLock) {
                output.writeByte(TYPE_PONG)
                output.writeInt(payload.size)
                output.write(payload)
                output.flush()
            }
        } catch (e: Exception) {
            Log.w(TAG, "TLS pong send failed: ${e.javaClass.simpleName}")
            close()
        }
    }

    private fun readLine(input: InputStream, maxLength: Int): String? {
        val buffer = ByteArrayOutputStream()
        while (buffer.size() <= maxLength) {
            val b = input.read()
            when {
                b == -1 -> return null
                b == '\n'.code -> return String(buffer.toByteArray(), Charsets.UTF_8)
                b == '\r'.code -> Unit
                else -> buffer.write(b)
            }
        }
        return null
    }

    private fun writeLong(out: DataOutputStream, value: Long) {
        for (i in 7 downTo 0) {
            out.write(((value ushr (i * 8)) and 0xFF).toInt())
        }
    }

    override fun close() {
        running = false
        synchronized(queueLock) {
            frameQueue.clear()
            audioQueue.clear()
            preferAudio = false
            queueLock.notifyAll()
        }
        synchronized(lock) { closeLocked() }
    }

    private fun closeLocked() {
        try { inStream?.close() } catch (_: Exception) {}
        try { out?.close() } catch (_: Exception) {}
        try { socket?.close() } catch (_: Exception) {}
        socket = null
        out = null
        inStream = null
    }

    /// Preserve aspect ratio, cap max edge, round both dims to a multiple of 16.
    fun maxEdgeToSize(maxEdge: Int, width: Int, height: Int): IntArray {
        val scale = if (maxEdge <= 0) 1.0f else maxEdge.toFloat() / maxOf(width, height).coerceAtLeast(1)
        var w = (width * scale).toInt()
        var h = (height * scale).toInt()
        w = (w / 16 * 16).coerceAtLeast(16)
        h = (h / 16 * 16).coerceAtLeast(16)
        return intArrayOf(w, h)
    }
}

/// Briefly binds a ServerSocket to port 0 to obtain a real local port (>=1024)
/// for the session_offer.media_port field. The socket is not used to accept;
/// Android connects to Mac's port from the answer.
fun allocateLocalMediaPort(): Int {
    return try {
        ServerSocket(0).use { it.localPort }
    } catch (e: Exception) {
        0
    }
}
