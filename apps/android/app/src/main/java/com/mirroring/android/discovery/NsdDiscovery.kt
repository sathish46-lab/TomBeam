package com.mirroring.android.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import com.mirroring.android.AppVariant
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.nio.charset.StandardCharsets

private val SERVICE_NAME = AppVariant.bonjourServiceType
private const val DISCOVER_TIMEOUT_MS = 10_000L

data class DiscoveredService(
    val host: String,
    val port: Int,
    val macDeviceId: String?,
)

class NsdDiscovery(private val context: Context) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val scheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor()
    private var discoveryStarted = false
    private lateinit var discoveryListener: NsdManager.DiscoveryListener

    fun discover(onFound: (DiscoveredService) -> Unit): () -> Unit {
        if (discoveryStarted) throw IllegalStateException("discovery already running")
        discoveryStarted = true
        discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(registrationType: String) {}
            override fun onDiscoveryStopped(registrationType: String) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                if (info.serviceType.contains(SERVICE_NAME, ignoreCase = true)) {
                    val resolveListener = object : NsdManager.ResolveListener {
                        override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                        override fun onServiceResolved(info: NsdServiceInfo) {
                            val host = info.host?.hostAddress
                            val port = info.port
                            val attributes = info.attributes
                            val macDeviceId = attributes["mac_id"]?.let { String(it, StandardCharsets.UTF_8) }
                                ?: attributes["mac_device_id"]?.let { String(it, StandardCharsets.UTF_8) }
                            if (host != null && port > 0) {
                                mainHandler.post { onFound(DiscoveredService(host, port, macDeviceId)) }
                            }
                        }
                    }
                    nsdManager.resolveService(info, resolveListener)
                }
            }
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onStartDiscoveryFailed(registrationType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(registrationType: String, errorCode: Int) {}
        }
        nsdManager.discoverServices(SERVICE_NAME, NsdManager.PROTOCOL_DNS_SD, discoveryListener)
        return { stopDiscovery() }
    }

    fun stopDiscovery() {
        if (!discoveryStarted) return
        discoveryStarted = false
        try { nsdManager.stopServiceDiscovery(discoveryListener) } catch (_: Exception) {}
    }

    fun shutdown() {
        stopDiscovery()
        scheduler.shutdown()
    }
}
