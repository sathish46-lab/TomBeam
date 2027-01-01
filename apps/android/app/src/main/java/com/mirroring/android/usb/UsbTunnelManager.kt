package com.mirroring.android.usb

import android.content.Context
import com.mirroring.android.AppVariant
import com.mirroring.android.domain.TestControlHost
import java.net.InetSocketAddress
import java.net.Socket
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

enum class TransportMode(val key: String) {
    AUTO("auto"),
    USB("usb"),
    WIFI("wifi");

    companion object {
        fun fromKey(key: String?): TransportMode =
            entries.firstOrNull { it.key.equals(key, ignoreCase = true) } ?: AUTO
    }
}

object TransportModeStore {
    private val PREFS = AppVariant.prefsSettings
    private const val KEY = "transport_mode"
    private val _mode = MutableStateFlow(TransportMode.AUTO)
    val mode: StateFlow<TransportMode> = _mode

    fun read(context: Context): TransportMode {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null)
        val mode = TransportMode.fromKey(raw)
        _mode.value = mode
        TestControlHost.mode = mode.key
        return mode
    }

    fun write(context: Context, mode: TransportMode) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY, mode.key)
            .apply()
        _mode.value = mode
        TestControlHost.mode = mode.key
    }
}

/** Probes whether a TCP port is reachable on a given host. */
interface PortProbe {
    fun probe(host: String, port: Int, timeoutMs: Int): Boolean
}

class DefaultPortProbe : PortProbe {
    override fun probe(host: String, port: Int, timeoutMs: Int): Boolean {
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, port), timeoutMs)
                socket.isConnected
            }
        } catch (_: Exception) {
            false
        }
    }
}

/**
 * Detects whether the macOS `adb reverse` tunnel is active so the phone can
 * reach the Mac's TLS signaling server at `127.0.0.1:<port>` over USB.
 *
 * Detection is a best-effort TCP connect to the loopback port with a short
 * timeout. A successful connect means `adb reverse tcp:<port> tcp:<port>` is
 * in place on the Mac and the phone should use `127.0.0.1` instead of the
 * Wi-Fi-discovered host.
 *
 * Pairing and mutual TLS are unchanged: the phone still uses [PinnedTlsClient]
 * with strict SHA-256 certificate fingerprint pinning. The only difference is
 * the destination host (loopback vs. discovered Wi-Fi host), so a paired device
 * works across Wi-Fi and USB without re-pairing.
 */
class UsbTunnelManager(
    private val port: Int = TLS_SERVER_PORT,
    private val probe: PortProbe = DefaultPortProbe(),
    private val timeoutMs: Int = 800,
) {

    /** True when `127.0.0.1:<port>` accepts a TCP connection (reverse tunnel up). */
    fun isTunnelActive(): Boolean = probe.probe("127.0.0.1", port, timeoutMs)

    /** Host to use for the signaling connection: loopback when USB is up, empty when Wi-Fi discovery should be used. */
    fun signalingHost(): String = if (isTunnelActive()) "127.0.0.1" else ""

    companion object {
        /** Must match TLSServer.defaultPort on macOS. */
        val TLS_SERVER_PORT = AppVariant.signalingPort
        /** Must match USBDeviceManager.usbMediaPort on macOS. */
        val USB_MEDIA_PORT = AppVariant.usbMediaPort

        fun isLoopback(host: String): Boolean =
            host == "127.0.0.1" || host == "::1" || host.equals("localhost", ignoreCase = true)
    }
}
