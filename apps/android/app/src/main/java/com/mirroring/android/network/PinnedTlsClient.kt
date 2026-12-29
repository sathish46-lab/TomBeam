package com.mirroring.android.network

import android.util.Base64
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManager
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager
import com.mirroring.android.domain.sha256Hex

private const val FRAME_READ_TIMEOUT_MS = 10_000
private const val TLS_CONNECT_TIMEOUT_MS = 10_000
private const val MAX_MESSAGE_BYTES = 2 * 1024 * 1024

/// WebSocket keepalive: send a ping every 30 s, expect a pong within 60 s.
private const val KEEPALIVE_PING_INTERVAL_MS = 30_000
private const val KEEPALIVE_PONG_TIMEOUT_MS = 60_000

class PinTrustManager(private val pinnedFingerprintSha256: String?) : X509TrustManager {
    /** Fingerprint of the leaf certificate presented by the server, if the handshake ran. */
    var observedFingerprint: String? = null
        private set

    override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) {
        // Client auth is not used by the Android client.
    }

    override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
        if (chain.isEmpty()) throw CertificateException("empty certificate chain")
        val der = chain[0].encoded ?: throw CertificateException("leaf certificate has no DER encoding")
        val fingerprint = sha256Hex(der)
        observedFingerprint = fingerprint
        if (pinnedFingerprintSha256 != null &&
            !fingerprint.equals(pinnedFingerprintSha256, ignoreCase = true)
        ) {
            throw CertificateException("TLS certificate pin mismatch")
        }
        // When pinnedFingerprintSha256 is null (manual check code entry), pinning is skipped.
        // The check code match on both sides provides the verification instead.
    }

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

class PinnedTlsClient private constructor(
    private val pinnedFingerprintSha256: String?,
    private val keyManagers: Array<KeyManager>?,
) {
    private var socket: SSLSocket? = null
    private var input: InputStream? = null
    private var output: OutputStream? = null
    private var receiveCallback: ((String) -> Unit)? = null
    private var closedCallback: (() -> Unit)? = null
    private var receiveExecutor: ExecutorService? = null
    @Volatile private var receiveRunning = false
    private var trustManager: PinTrustManager? = null

    /// WebSocket keepalive state.
    private var keepAliveExecutor: ScheduledExecutorService? = null
    @Volatile private var lastPongTime: Long = 0

    /** Fingerprint of the server certificate seen during [connect], if handshake succeeded. */
    val observedServerFingerprint: String?
        get() = trustManager?.observedFingerprint

    fun connect(host: String, port: Int) {
        val manager = PinTrustManager(pinnedFingerprintSha256)
        trustManager = manager
        val raw = createPinnedTlsSocket(
            host = host,
            port = port,
            trustManager = manager,
            keyManagers = keyManagers,
            connectTimeoutMs = TLS_CONNECT_TIMEOUT_MS,
            readTimeoutMs = FRAME_READ_TIMEOUT_MS,
        )
        // WebSocket text handshake over the TLS channel.
        val keyBytes = ByteArray(16)
        SecureRandom().nextBytes(keyBytes)
        val key = Base64.encodeToString(keyBytes, Base64.NO_WRAP)
        val request =
            "GET / HTTP/1.1\r\n" +
                "Host: $host:$port\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                "Sec-WebSocket-Key: $key\r\n" +
                "Sec-WebSocket-Version: 13\r\n" +
                "\r\n"
        output = raw.outputStream
        input = raw.inputStream
        output!!.write(request.toByteArray(java.nio.charset.StandardCharsets.UTF_8))
        output!!.flush()
        val response = readUntilBlankLine(input!!)
        if (!response.contains(" 101 ")) {
            throw IOException("WebSocket handshake failed: $response")
        }
        // Keepalive/control traffic may be idle for longer than the handshake
        // timeout; blocking reads are unblocked by close().
        raw.soTimeout = 0
        socket = raw
    }

    @Synchronized
    fun sendText(text: String) {
        val out = output ?: throw IOException("not connected")
        val payload = text.toByteArray(java.nio.charset.StandardCharsets.UTF_8)
        if (payload.size > MAX_MESSAGE_BYTES) throw IOException("message too large")
        val maskKey = ByteArray(4)
        SecureRandom().nextBytes(maskKey)
        val masked = ByteArray(payload.size)
        for (i in payload.indices) {
            masked[i] = (payload[i].toInt() xor maskKey[i % 4].toInt()).toByte()
        }
        out.write(encodeTextFrame(masked, maskKey))
        out.flush()
    }

    fun receiveText(): String? {
        val inputStream = input ?: return null
        while (true) {
            val frame = readWebSocketFrame(inputStream) ?: return null
            when (frame.opcode) {
                0x1 -> return String(frame.payload, java.nio.charset.StandardCharsets.UTF_8)
                0x9 -> sendPong(frame.payload) // ping -> pong
                0xA -> lastPongTime = System.currentTimeMillis() // pong
                0x8 -> return null // close
                else -> throw IOException("unexpected opcode ${frame.opcode}")
            }
        }
    }

    internal fun readWebSocketTextFrame(inputStream: InputStream): String? {
        val frame = readWebSocketFrame(inputStream) ?: return null
        if (frame.opcode != 0x1) throw IOException("expected text frame, got op=${frame.opcode}")
        return String(frame.payload, java.nio.charset.StandardCharsets.UTF_8)
    }

    internal data class WebSocketFrame(val opcode: Int, val payload: ByteArray)

    internal fun readWebSocketFrame(inputStream: InputStream): WebSocketFrame? {
        val b0 = readByte(inputStream)
        if (b0 == -1) return null
        val b1 = readByte(inputStream)
        if (b1 == -1) return null
        val fin = (b0 and 0x80) != 0
        val opcode = b0 and 0x0F
        if (!fin) throw IOException("expected final frame, got fin=$fin opcode=$opcode")
        val masked = (b1 and 0x80) != 0
        var length = b1 and 0x7F
        var extra = 0
        if (length == 126) extra = 2
        else if (length == 127) extra = 8
        val ext = readFully(inputStream, extra)
        length = when {
            extra == 0 -> length
            extra == 2 -> ((ext[0].toInt() and 0xFF) shl 8) or (ext[1].toInt() and 0xFF)
            else -> {
                var v = 0L
                for (byte in ext) v = (v shl 8) or (byte.toInt().toLong() and 0xFFL)
                if (v > Int.MAX_VALUE) throw IOException("frame too large")
                v.toInt()
            }
        }
        if (length > MAX_MESSAGE_BYTES) throw IOException("frame too large")
        val maskKey = if (masked) readFully(inputStream, 4) else null
        val payload = readFully(inputStream, length)
        val unmasked = if (masked) {
            ByteArray(length) { i -> (payload[i].toInt() xor (maskKey!![i % 4].toInt())).toByte() }
        } else payload
        return WebSocketFrame(opcode, unmasked)
    }

    fun setReceiveCallback(callback: (String) -> Unit) {
        receiveCallback = callback
    }

    fun setClosedCallback(callback: () -> Unit) {
        closedCallback = callback
    }

    fun startReceiving() {
        if (receiveRunning) return
        receiveRunning = true
        lastPongTime = System.currentTimeMillis()
        receiveExecutor = Executors.newSingleThreadExecutor()
        receiveExecutor!!.submit {
            try {
                while (receiveRunning) {
                    val text = receiveText() ?: break
                    receiveCallback?.invoke(text)
                }
            } catch (e: Exception) {
                android.util.Log.e("PinnedTlsClient", "receiveLoop failed: ${e.javaClass.simpleName}: ${e.message}", e)
            } finally {
                val unexpected = receiveRunning
                receiveRunning = false
                stopKeepAlive()
                if (unexpected) closedCallback?.invoke()
            }
        }
        startKeepAlive()
    }

    fun stopReceiving() {
        receiveRunning = false
        receiveExecutor?.shutdownNow()
        receiveExecutor = null
        stopKeepAlive()
    }

    /// Sends a WebSocket ping frame to keep the connection alive.
    fun sendPing() {
        val payload = ByteArray(0)
        sendFrame(opcode = 0x9, payload = payload, mask = true)
    }

    /// Sends a WebSocket pong frame in reply to a ping.
    private fun sendPong(payload: ByteArray) {
        sendFrame(opcode = 0xA, payload = payload, mask = false)
    }

    /// Starts the keepalive scheduler: sends a ping every interval, closes if no pong.
    private fun startKeepAlive() {
        stopKeepAlive()
        keepAliveExecutor = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "TlsKeepAlive").apply { isDaemon = true }
        }
        keepAliveExecutor!!.scheduleAtFixedRate({
            try {
                val now = System.currentTimeMillis()
                if (now - lastPongTime > KEEPALIVE_PONG_TIMEOUT_MS.toLong()) {
                    android.util.Log.w("PinnedTlsClient", "keepalive pong timeout, closing")
                    close()
                    return@scheduleAtFixedRate
                }
                sendPing()
            } catch (e: Exception) {
                android.util.Log.w("PinnedTlsClient", "keepalive ping failed: ${e.message}")
            }
        }, KEEPALIVE_PING_INTERVAL_MS.toLong(), KEEPALIVE_PING_INTERVAL_MS.toLong(), TimeUnit.MILLISECONDS)
    }

    private fun stopKeepAlive() {
        keepAliveExecutor?.shutdownNow()
        keepAliveExecutor = null
    }

    fun close() {
        stopKeepAlive()
        try { input?.close() } catch (_: Exception) {}
        try { output?.close() } catch (_: Exception) {}
        try { socket?.close() } catch (_: Exception) {}
        socket = null; input = null; output = null
    }

    private fun readUntilBlankLine(input: InputStream): String {
        val sb = StringBuilder()
        val buf = ByteArray(1)
        var prevCr = false
        var consecutiveCrLf = 0
        while (true) {
            val n = input.read(buf)
            if (n == -1) break
            val c = buf[0].toChar()
            sb.append(c)
            if (c == '\n') {
                if (prevCr) consecutiveCrLf++ else consecutiveCrLf = 0
                if (consecutiveCrLf >= 2) break
                prevCr = false
            } else if (c == '\r') {
                prevCr = true
            } else {
                prevCr = false
                consecutiveCrLf = 0
            }
        }
        return sb.toString()
    }

    private fun readByte(input: InputStream): Int {
        val b = ByteArray(1)
        return if (input.read(b) == 1) b[0].toInt() and 0xFF else -1
    }

    private fun readFully(input: InputStream, count: Int): ByteArray {
        if (count == 0) return ByteArray(0)
        val buf = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val n = input.read(buf, offset, count - offset)
            if (n == -1) throw IOException("eof")
            offset += n
        }
        return buf
    }

    @Synchronized
    private fun sendFrame(opcode: Int, payload: ByteArray, mask: Boolean) {
        val out = output ?: throw IOException("not connected")
        if (payload.size > MAX_MESSAGE_BYTES) throw IOException("message too large")
        val maskKey = if (mask) ByteArray(4).apply { SecureRandom().nextBytes(this) } else null
        val masked = if (mask) {
            ByteArray(payload.size) { i -> (payload[i].toInt() xor (maskKey!![i % 4].toInt())).toByte() }
        } else payload
        out.write(encodeFrame(masked, maskKey, opcode))
        out.flush()
    }

    private fun encodeFrame(payload: ByteArray, maskKey: ByteArray?, opcode: Int): ByteArray {
        val len = payload.size
        val hasMask = maskKey != null
        val lenBytes = when {
            len < 126 -> byteArrayOf((len or (if (hasMask) 0x80 else 0)).toByte())
            len <= 0xFFFF -> {
                val b = ByteArray(2)
                b[0] = (len ushr 8 and 0xFF).toByte()
                b[1] = (len and 0xFF).toByte()
                byteArrayOf((126 or (if (hasMask) 0x80 else 0)).toByte()) + b
            }
            else -> {
                val b = ByteArray(8)
                var v = len.toLong()
                for (idx in 7 downTo 0) {
                    b[idx] = (v and 0xFF).toByte()
                    v = v ushr 8
                }
                byteArrayOf((127 or (if (hasMask) 0x80 else 0)).toByte()) + b
            }
        }
        val maskPart = if (hasMask) maskKey!! else ByteArray(0)
        val payloadPart = if (hasMask) {
            ByteArray(len) { i -> (payload[i].toInt() xor (maskKey[i % 4].toInt())).toByte() }
        } else payload
        return byteArrayOf((0x80 or opcode).toByte()) + lenBytes + maskPart + payloadPart
    }

    private fun encodeTextFrame(payload: ByteArray, maskKey: ByteArray): ByteArray =
        encodeFrame(payload, maskKey, 0x1)

    companion object {
        fun create(pinnedFingerprintSha256: String?): PinnedTlsClient =
            PinnedTlsClient(pinnedFingerprintSha256, null)

        fun createWithClientCert(
            pinnedFingerprintSha256: String?,
            keyManagers: Array<KeyManager>,
        ): PinnedTlsClient =
            PinnedTlsClient(pinnedFingerprintSha256, keyManagers)
    }
}

internal fun createPinnedTlsSocket(
    host: String,
    port: Int,
    trustManager: PinTrustManager,
    keyManagers: Array<KeyManager>?,
    connectTimeoutMs: Int,
    readTimeoutMs: Int,
    onTlsClientCreated: (() -> Unit)? = null,
    onConnectStarted: (() -> Unit)? = null,
    onHandshakeDone: (() -> Unit)? = null,
): SSLSocket {
    val context = SSLContext.getInstance("TLS")
    context.init(keyManagers, arrayOf<TrustManager>(trustManager), SecureRandom())
    val raw = Socket().apply {
        tcpNoDelay = true
        keepAlive = true
        soTimeout = readTimeoutMs
    }
    onTlsClientCreated?.invoke()
    onConnectStarted?.invoke()
    raw.connect(InetSocketAddress(host, port), connectTimeoutMs)
    val ssl = context.socketFactory.createSocket(raw, host, port, true) as SSLSocket
    ssl.soTimeout = readTimeoutMs
    // The pinned SHA-256 server-certificate fingerprint is the identity check.
    // Self-signed certificates are not issued for LAN IPs or 127.0.0.1, so
    // hostname verification cannot be used in addition to pinning.
    val params = ssl.sslParameters
    params.endpointIdentificationAlgorithm = null
    ssl.sslParameters = params
    ssl.startHandshake()
    onHandshakeDone?.invoke()
    return ssl
}

internal fun isLoopbackHost(host: String): Boolean {
    return host.equals("127.0.0.1", ignoreCase = true)
        || host.equals("::1", ignoreCase = true)
        || host.equals("localhost", ignoreCase = true)
        || runCatching { InetAddress.getByName(host).isLoopbackAddress }.getOrElse { false }
}
