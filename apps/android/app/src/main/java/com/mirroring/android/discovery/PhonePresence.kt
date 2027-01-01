package com.mirroring.android.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.ext.SdkExtensions
import android.util.Log
import com.mirroring.android.AppVariant
import java.net.ServerSocket

/**
 * Advertises this phone's presence on the local Wi-Fi network so the Mac can
 * mark paired devices as reachable over Wi-Fi. A real listening socket backs
 * the advertised port so the Mac can verify reachability and drop the badge
 * quickly when Wi-Fi is turned off or the app stops.
 */
class PhonePresence(private val context: Context) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private var listener: NsdManager.RegistrationListener? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var serverSocket: ServerSocket? = null
    @Volatile private var accepting = false
    private var acceptThread: Thread? = null

    fun start(deviceId: String) {
        if (listener != null) return
        val socket = try {
            ServerSocket(0)
        } catch (e: Exception) {
            Log.w(TAG, "could not open presence socket: ${e.message}")
            return
        }
        serverSocket = socket
        accepting = true
        acceptThread = Thread({
            while (accepting) {
                try {
                    socket.accept().close()
                } catch (e: Exception) {
                    if (accepting) Log.w(TAG, "accept failed: ${e.message}")
                    break
                }
            }
        }, "PhonePresenceAccept").apply {
            isDaemon = true
            start()
        }

        val advertisedPort = socket.localPort
        val info = NsdServiceInfo().apply {
            serviceName = AppVariant.phonePresenceServiceName
            serviceType = AppVariant.phonePresenceServiceType
            port = advertisedPort
            setAttribute("device_id", deviceId)
        }
        val registrationListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
                Log.i(TAG, "registered name=${serviceInfo.serviceName} port=$advertisedPort id=$deviceId")
            }

            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "registration failed name=${serviceInfo.serviceName} error=$errorCode")
            }

            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {
                Log.i(TAG, "unregistered name=${serviceInfo.serviceName}")
            }

            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "unregistration failed name=${serviceInfo.serviceName} error=$errorCode")
            }
        }

        acquireMulticastLock()
        listener = registrationListener
        try {
            nsdManager.registerService(info, NsdManager.PROTOCOL_DNS_SD, registrationListener)
        } catch (e: Exception) {
            Log.w(TAG, "registerService threw: ${e.message}")
            listener = null
            stopSocket()
            releaseMulticastLock()
        }
    }

    fun stop() {
        val active = listener
        listener = null
        if (active != null) {
            try {
                nsdManager.unregisterService(active)
            } catch (e: Exception) {
                Log.w(TAG, "unregisterService threw: ${e.message}")
            }
        }
        stopSocket()
        releaseMulticastLock()
    }

    private fun stopSocket() {
        accepting = false
        try {
            serverSocket?.close()
        } catch (_: Exception) {
        }
        serverSocket = null
        acceptThread = null
    }

    private fun acquireMulticastLock() {
        val needsLock = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            SdkExtensions.getExtensionVersion(Build.VERSION_CODES.TIRAMISU) < 7
        if (!needsLock || multicastLock != null) return
        val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
        multicastLock = wifi.createMulticastLock(TAG).apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseMulticastLock() {
        multicastLock?.release()
        multicastLock = null
    }

    companion object {
        private const val TAG = "PhonePresence"
        val SERVICE_TYPE = AppVariant.phonePresenceServiceType
    }
}
