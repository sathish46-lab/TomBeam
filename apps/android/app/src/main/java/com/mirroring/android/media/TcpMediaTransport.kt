package com.mirroring.android.media

import android.util.Log
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException

/// Multiplexed binary media/control socket over TCP.
///
/// Frame formats (all multibyte big-endian):
///   0x01 video NAL  (Android -> Mac): [0x01][4-byte length][NAL bytes]
///   0x02 control    (Mac   -> Android): [0x02][2-byte maxEdge][2-byte bitrateMbps]
///
/// NOTE: plain framing per the requested spec. The requested TCP mode overrides
/// the AGENTS.md UDP media rule; media payload itself is not encrypted here.
class TcpMediaTransport(
    private val host: String,
    private val port: Int,
) {
    private companion object {
        const val TAG = "TcpMediaTransport"
        const val TYPE_VIDEO = 0x01
        const val TYPE_CONTROL = 0x02
        const val MAX_NAL_LEN = 4_000_000
    }

    private val lock = Any()
    @Volatile private var socket: Socket? = null
    @Volatile private var out: DataOutputStream? = null
    @Volatile private var inStream: DataInputStream? = null
    @Volatile private var running = false
    @Volatile private var receiverThread: Thread? = null
    @Volatile var bytesSent: Long = 0
        private set
    @Volatile var framesSent: Long = 0
        private set

    var onVideoNal: ((ByteArray) -> Unit)? = null
    var onControl: ((Int /*maxEdge*/, Int /*bitrateMbps*/) -> Unit)? = null

    fun connect(): Boolean {
        closeLocked()
        return try {
            val s = Socket().apply {
                setTcpNoDelay(true)
                setSoTimeout(5000)
                setKeepAlive(true)
            }
            s.connect(InetSocketAddress(host, port), 5000)
            val o = DataOutputStream(s.outputStream)
            val i = DataInputStream(s.inputStream)
            synchronized(lock) {
                socket = s
                out = o
                inStream = i
                running = true
            }
            receiverThread = Thread({ receiveLoop(s, i) }, "TcpMediaReceiver")
            receiverThread?.start()
            Log.d(TAG, "Connected to $host:$port TCP_NODELAY=true")
            true
        } catch (e: Exception) {
            Log.w(TAG, "TCP media connect failed: ${e.message}")
            close()
            false
        }
    }

    private fun receiveLoop(socket: Socket, input: DataInputStream) {
        val typeBuf = ByteArray(1)
        while (running) {
            try {
                input.readFully(typeBuf)
            } catch (e: SocketTimeoutException) {
                continue
            } catch (e: Exception) {
                if (running) Log.w(TAG, "TCP media read failed: ${e.message}")
                break
            }
            val type = typeBuf[0].toInt() and 0xFF
            when (type) {
                TYPE_VIDEO -> {
                    val lenBuf = ByteArray(4)
                    input.readFully(lenBuf)
                    val len = ((lenBuf[0].toInt() and 0xFF) shl 24) or
                              ((lenBuf[1].toInt() and 0xFF) shl 16) or
                              ((lenBuf[2].toInt() and 0xFF) shl 8) or
                              (lenBuf[3].toInt() and 0xFF)
                    if (len <= 0 || len > MAX_NAL_LEN) {
                        Log.w(TAG, "Invalid NAL length $len")
                        break
                    }
                    val nal = ByteArray(len)
                    input.readFully(nal)
                    onVideoNal?.invoke(nal)
                }
                TYPE_CONTROL -> {
                    val ctrl = ByteArray(4)
                    input.readFully(ctrl)
                    val maxEdge = ((ctrl[0].toInt() and 0xFF) shl 8) or (ctrl[1].toInt() and 0xFF)
                    val bitrateMbps = ((ctrl[2].toInt() and 0xFF) shl 8) or (ctrl[3].toInt() and 0xFF)
                    Log.d(TAG, "Control maxEdge=$maxEdge bitrate=$bitrateMbps Mbps")
                    onControl?.invoke(maxEdge, bitrateMbps)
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

    fun sendNals(nals: List<ByteArray>) {
        val o: DataOutputStream?
        synchronized(lock) { o = out }
        if (o == null || !running) return
        try {
            for (nal in nals) {
                o.writeByte(TYPE_VIDEO)
                o.writeInt(nal.size) // big-endian
                o.write(nal)
                o.flush()
                bytesSent += nal.size.toLong() + 5
                framesSent++
            }
        } catch (e: Exception) {
            Log.w(TAG, "TCP media send failed: ${e.message}")
            close()
        }
    }

    fun sendControl(maxEdge: Int, bitrateMbps: Int) {
        val o: DataOutputStream?
        synchronized(lock) { o = out }
        if (o == null || !running) return
        try {
            o.writeByte(TYPE_CONTROL)
            o.writeShort(maxEdge) // Java writeShort(int): 2 bytes big-endian
            o.writeShort(bitrateMbps)
            o.flush()
        } catch (e: Exception) {
            Log.w(TAG, "TCP control send failed: ${e.message}")
            close()
        }
    }

    fun close() {
        running = false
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
