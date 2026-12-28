package com.mirroring.android.media

import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketException
import java.net.UnknownHostException

/// Direction of the UDP media stream. Each direction has its own
/// key/salt derived from the media secret and its own packet counter.
enum class UdpDirection {
    /// Phone -> Mac
    PHONE_TO_MAC,
    /// Mac -> phone
    MAC_TO_PHONE,
}

/// Android UDP media transport for Wi-Fi media (U2a).
///
/// Sends encrypted H.264 NALs over UDP to the Mac's media port.
/// Uses the 26-byte UdpMediaHeader (cleartext) as AAD for AES-128-GCM.
/// Keys and per-direction salts are derived from the session media secret
/// via HKDF-SHA256. Nonce = 4-byte direction salt + 8-byte packet counter.
///
/// No receiver class yet (U2b). Control and session setup stay on
/// mutual-TLS TCP.
class UdpMediaTransport internal constructor(
    private val crypto: UdpMediaCrypto,
    private val direction: UdpDirection,
) : MediaTransport {
    private val TAG = "UdpMediaTransport"
    private val socket: DatagramSocket
    private var remoteAddress: InetAddress? = null
    private var remotePort: Int = 0

    /// Packet counter for this direction. Never reused or wrapped within a session.
    private var counter: Long = 0

    /// Frame id counter for this direction.
    private var frameIdCounter: Long = 0

    override var bytesSent: Long = 0
    override var framesSent: Long = 0

    /// Milliseconds spent blocked on output write.
    override var writeBlockMsTotal: Long = 0
    /// Milliseconds spent blocked waiting for send queue.
    override var queueWaitMsTotal: Long = 0
    override val framesDropped: Long = 0
    override val framesDiscarded: Long = 0

    override var onStaleFrameDropped: (() -> Unit)? = null
    override var onBitrateDown: ((Int) -> Unit)? = null
    override var onBitrateUp: ((Int) -> Unit)? = null
    override var onPong: ((ByteArray) -> Unit)? = null
    override var onControl: ((Int, Int, Int) -> Unit)? = null

    init {
        try {
            socket = DatagramSocket(null).apply {
                reuseAddress = true
                bind(InetSocketAddress(0))
            }
        } catch (e: SocketException) {
            throw IllegalStateException("Failed to create UDP socket", e)
        }
    }

    val localPort: Int
        get() = socket.localPort

    /// Set the remote destination (Mac's UDP media port from session_answer).
    fun setRemote(host: String, port: Int) {
        try {
            remoteAddress = InetAddress.getByName(host)
            remotePort = port
        } catch (e: UnknownHostException) {
            Log.w(TAG, "Unknown host $host", e)
        }
    }

    /// Send encrypted video NALs over UDP.
    /// Fragments are created by H264Packetizer; each fragment becomes one datagram.
    fun sendFrame(frameId: Long, captureTimeUs: Long, fragments: List<H264Fragment>): Int {
        if (fragments.isEmpty() || remoteAddress == null) return 0
        var sent = 0
        val packetCount = fragments.size
        for ((index, fragment) in fragments.withIndex()) {
            counter++
            val isKey = index == 0
            val isLast = index == packetCount - 1
            var flags = 0
            if (isKey) flags = flags or UdpMediaHeader.FLAG_KEY
            if (isLast) flags = flags or UdpMediaHeader.FLAG_LAST
            val header = UdpMediaHeader(
                version = 1,
                flags = flags,
                frameId = frameId,
                packetIndex = index.toInt(),
                packetCount = packetCount,
                captureTimeUs = captureTimeUs,
                counter = counter,
            )
            val headerBytes = header.encode()
            val encrypted = crypto.seal(headerBytes, fragment.payload, counter)
            val packet = DatagramPacket(encrypted, encrypted.size, remoteAddress, remotePort)
            try {
                socket.send(packet)
                sent++
                bytesSent += encrypted.size
            } catch (e: Exception) {
                Log.w(TAG, "UDP send failed: ${e.message}")
            }
        }
        return sent
    }

    /// Send a ping with 8-byte timestamp payload.
    override fun sendPing(timestampUs: Long): Boolean {
        if (remoteAddress == null) return false
        counter++
        val header = UdpMediaHeader(
            version = 1,
            flags = 0,
            frameId = 0,
            packetIndex = 0,
            packetCount = 1,
            captureTimeUs = timestampUs,
            counter = counter,
        )
        val headerBytes = header.encode()
        val payload = ByteArray(8)
        for (i in 0 until 8) {
            payload[i] = ((timestampUs ushr (56 - i * 8)) and 0xFFL).toByte()
        }
        return try {
            val encrypted = crypto.seal(headerBytes, payload, counter)
            val packet = DatagramPacket(encrypted, encrypted.size, remoteAddress, remotePort)
            socket.send(packet)
            true
        } catch (e: Exception) {
            Log.w(TAG, "UDP ping send failed: ${e.message}")
            false
        }
    }

    override fun close() {
        try { socket.close() } catch (_: Exception) {}
    }

    /// No-op for UDP (connectionless). Returns true when the socket is bound.
    override fun connect(): Boolean = socket.isBound

    /// Send a list of H.264 NALs as one frame over UDP.
    override fun sendNals(nals: List<ByteArray>, timestampUs: Long, keyframe: Boolean) {
        if (nals.isEmpty() || remoteAddress == null) return
        val validNals = nals.filter { it.isNotEmpty() }
        if (validNals.isEmpty()) return
        val lastIdx = validNals.size - 1
        val fragments = validNals.mapIndexed { i, nal ->
            var flags = 0
            if (i == 0 && keyframe) flags = flags or UdpMediaHeader.FLAG_KEY
            if (i == lastIdx) flags = flags or UdpMediaHeader.FLAG_LAST
            H264Fragment(flags = flags, fragmentIndex = i, fragmentCount = validNals.size, payload = nal)
        }
        frameIdCounter++
        val sent = sendFrame(frameId = frameIdCounter, captureTimeUs = timestampUs, fragments = fragments)
        if (sent > 0) {
            framesSent++
        }
    }

    companion object {
        /// Create a UDP transport from a 64-char hex media secret (from session_answer).
        fun createFromSecret(secretHex: String, direction: UdpDirection): UdpMediaTransport {
            require(secretHex.length == 64) { "media secret must be 64 hex chars" }
            val secret = ByteArray(32)
            for (i in 0 until 32) {
                val idx = i * 2
                secret[i] = ((Character.digit(secretHex[idx], 16) shl 4) or
                    Character.digit(secretHex[idx + 1], 16)).toByte()
            }
            val crypto = UdpMediaCrypto.derive(secret, "phone-to-Mac")
            return UdpMediaTransport(crypto, direction)
        }
    }
}

/// Common interface for media transports (TCP and UDP) so ShareSession can
/// use either interchangeably.
interface MediaTransport {
    fun connect(): Boolean
    fun close()
    fun sendNals(nals: List<ByteArray>, timestampUs: Long, keyframe: Boolean)
    fun sendAudioConfig(config: ByteArray) {}
    fun sendAudioFrame(accessUnit: ByteArray, timestampUs: Long) {}
    fun sendPing(nowMs: Long): Boolean
    var bytesSent: Long
    var framesSent: Long
    var writeBlockMsTotal: Long
    var queueWaitMsTotal: Long
    val framesDropped: Long get() = 0
    val framesDiscarded: Long get() = 0
    val audioFramesSent: Long get() = 0
    val audioFramesDropped: Long get() = 0
    var onStaleFrameDropped: (() -> Unit)?
    var onBitrateDown: ((Int) -> Unit)?
    var onBitrateUp: ((Int) -> Unit)?
    var onPong: ((ByteArray) -> Unit)?
    var onControl: ((Int, Int, Int) -> Unit)?
}
