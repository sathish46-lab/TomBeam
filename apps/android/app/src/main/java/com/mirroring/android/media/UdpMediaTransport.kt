package com.mirroring.android.media

import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress

class UdpMediaTransport(
    private val localSsrc: Long,
    private val remoteSsrc: Long,
    keyHex: String,
    saltHex: String,
) {
    private val socket = DatagramSocket(null).apply {
        reuseAddress = true
        bind(InetSocketAddress(0))
    }
    private val crypto = MediaCrypto(keyHex, saltHex)
    private val packetizer = H264Packetizer()
    private val replayWindow = ReplayWindow()
    private val receiverLock = Any()
    private var sequence: Long = 0
    private var frameSequence: Long = 0

    @Volatile private var remoteAddress: InetAddress? = null
    @Volatile private var remotePort: Int = 0
    @Volatile private var running = true
    @Volatile private var receiverThread: Thread? = null
    @Volatile var bytesSent: Long = 0
        private set
    @Volatile var framesSent: Long = 0
        private set

    val localPort: Int get() = socket.localPort
    val remoteSsrcValue: Long get() = remoteSsrc

    fun setRemote(host: String, port: Int) {
        remoteAddress = InetAddress.getByName(host)
        remotePort = port
        startReceiver()
    }

    private fun startReceiver() {
        synchronized(receiverLock) {
            if (receiverThread?.isAlive == true) return
            running = true
            val thread = Thread({ receiveLoop() }, "RawMediaReceiver")
            receiverThread = thread
            thread.start()
        }
    }

    private fun receiveLoop() {
        val buffer = ByteArray(2048)
        socket.soTimeout = 500
        while (running) {
            try {
                val packet = DatagramPacket(buffer, buffer.size)
                socket.receive(packet)
                val expectedAddress = remoteAddress ?: continue
                if (expectedAddress != packet.address || packet.port != remotePort) continue
                val datagram = packet.data.copyOfRange(packet.offset, packet.offset + packet.length)
                val opened = crypto.open(datagram)
                val header = opened.header
                if (header.ssrc != remoteSsrc) continue
                if (!replayWindow.accept(header.sequence)) continue
                when (header.type) {
                    MediaWire.TYPE_PING -> sendPong(header, opened.payload)
                    MediaWire.TYPE_PONG -> onPong?.invoke(opened.payload)
                    MediaWire.TYPE_KEYFRAME_REQUEST -> onKeyframeRequest?.invoke()
                    else -> {}
                }
            } catch (e: java.net.SocketTimeoutException) {
                // Poll running flag.
            } catch (e: Exception) {
                if (running) Log.w(TAG, "Media receive error: ${e.message}")
            }
        }
    }

    var onPong: ((ByteArray) -> Unit)? = null
    var onKeyframeRequest: (() -> Unit)? = null

    @Synchronized
    fun sendFrame(nals: List<ByteArray>, presentationTimeUs: Long, keyframe: Boolean): Int {
        val address = remoteAddress ?: return 0
        if (!running) return 0
        val timestamp = ((presentationTimeUs / 1000L) * 90L) and 0xFFFF_FFFFL
        val fragments = packetizer.packetize(nals, keyframe)
        if (fragments.isEmpty()) return 0
        frameSequence = (frameSequence + 1) and 0xFFFF_FFFFL
        if (frameSequence == 0L) frameSequence = 1
        var sent = 0
        for (fragment in fragments) {
            val header = MediaHeader(
                type = MediaWire.TYPE_VIDEO,
                flags = fragment.flags,
                codec = MediaWire.CODEC_H264,
                sequence = nextSequence(),
                timestamp = timestamp,
                ssrc = localSsrc,
                frameSequence = frameSequence,
                fragmentIndex = fragment.fragmentIndex,
                fragmentCount = fragment.fragmentCount,
                payloadLength = fragment.payload.size,
            )
            sent += send(header, fragment.payload, address)
        }
        if (sent > 0) {
            bytesSent += sent
            framesSent++
        }
        return sent
    }

    @Synchronized
    fun sendPing(nowMs: Long): Boolean {
        val address = remoteAddress ?: return false
        if (!running) return false
        val payload = ByteArray(8)
        writeLong(payload, 0, nowMs)
        val header = MediaHeader(
            type = MediaWire.TYPE_PING,
            flags = 0,
            codec = MediaWire.CODEC_NONE,
            sequence = nextSequence(),
            timestamp = (nowMs and 0xFFFF_FFFFL),
            ssrc = localSsrc,
            frameSequence = 0,
            fragmentIndex = 0,
            fragmentCount = 1,
            payloadLength = payload.size,
        )
        return send(header, payload, address) > 0
    }

    @Synchronized
    private fun sendPong(pingHeader: MediaHeader, payload: ByteArray) {
        val address = remoteAddress ?: return
        if (!running) return
        val header = MediaHeader(
            type = MediaWire.TYPE_PONG,
            flags = 0,
            codec = MediaWire.CODEC_NONE,
            sequence = nextSequence(),
            timestamp = pingHeader.timestamp,
            ssrc = localSsrc,
            frameSequence = 0,
            fragmentIndex = 0,
            fragmentCount = 1,
            payloadLength = payload.size,
        )
        send(header, payload, address)
    }

    @Synchronized
    private fun send(header: MediaHeader, payload: ByteArray, address: InetAddress): Int {
        return try {
            val datagram = crypto.seal(header, payload)
            if (datagram.size > MediaWire.MAX_DATAGRAM_SIZE) {
                Log.w(TAG, "Dropping oversized media datagram ${datagram.size}")
                return 0
            }
            socket.send(DatagramPacket(datagram, datagram.size, address, remotePort))
            datagram.size
        } catch (e: Exception) {
            Log.w(TAG, "UDP send failed: ${e.message}")
            0
        }
    }

    private fun nextSequence(): Long {
        sequence = (sequence + 1) and 0xFFFF_FFFFL
        if (sequence == 0L) sequence = 1
        return sequence
    }

    fun close() {
        running = false
        try { socket.close() } catch (_: Exception) {}
        receiverThread?.interrupt()
        receiverThread = null
    }

    companion object {
        private const val TAG = "UdpMediaTransport"
        fun reverseSsrc(ssrc: Long): Long = (ssrc xor 0xFFFF_FFFFL) and 0xFFFF_FFFFL

        fun writeLong(bytes: ByteArray, offset: Int, value: Long) {
            for (i in 7 downTo 0) {
                bytes[offset + (7 - i)] = ((value ushr (i * 8)) and 0xFF).toByte()
            }
        }

        fun readLong(bytes: ByteArray, offset: Int = 0): Long {
            var value = 0L
            for (i in 0 until 8) {
                value = (value shl 8) or (bytes[offset + i].toLong() and 0xFF)
            }
            return value
        }
    }
}
