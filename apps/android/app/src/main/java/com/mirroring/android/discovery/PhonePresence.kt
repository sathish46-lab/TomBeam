package com.mirroring.android.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.ext.SdkExtensions
import android.util.Log

/**
 * Advertises this phone's presence on the local Wi-Fi network so the Mac can
 * mark paired devices as reachable over Wi-Fi. The Mac only reads the service
 * instance and its `device_id` TXT record; it never connects to the SRV port.
 */
class PhonePresence(private val context: Context) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private var listener: NsdManager.RegistrationListener? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    fun start(deviceId: String) {
        if (listener != null) return
        val info = NsdServiceInfo().apply {
            serviceName = SERVICE_NAME
            serviceType = SERVICE_TYPE
            port = PRESENCE_PORT
            setAttribute("device_id", deviceId)
        }
        val registrationListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
                Log.i(TAG, "registered name=${serviceInfo.serviceName} type=${serviceInfo.serviceType} id=$deviceId")
            }

            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "registration failed name=${serviceInfo.serviceName} type=${serviceInfo.serviceType} error=$errorCode")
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
            releaseMulticastLock()
        }
    }

    fun stop() {
        val active = listener ?: return
        listener = null
        try {
            nsdManager.unregisterService(active)
        } catch (e: Exception) {
            Log.w(TAG, "unregisterService threw: ${e.message}")
        }
        releaseMulticastLock()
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
        const val SERVICE_TYPE = "_mirroring-phone._tcp"
        private const val SERVICE_NAME = "Mirroring Phone"
        private const val PRESENCE_PORT = 18082
    }
}
