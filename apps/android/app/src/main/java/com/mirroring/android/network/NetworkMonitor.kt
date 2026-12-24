package com.mirroring.android.network

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkRequest
import android.net.NetworkCapabilities
import android.util.Log

private const val TAG = "NetworkMonitor"

/// Monitors Wi-Fi connectivity. On network return (without requiring
/// VALIDATED), invokes [onNetworkAvailable] so the share session can
/// re-offer immediately instead of waiting for the next retry timer.
class NetworkMonitor(
    private val context: Context,
    private val onNetworkAvailable: () -> Unit,
) {
    private val connectivityManager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private var callback: ConnectivityManager.NetworkCallback? = null

    fun start() {
        stop()
        callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                Log.d(TAG, "Network available")
                if (isWiFi(network)) {
                    onNetworkAvailable()
                }
            }

            override fun onLost(network: Network) {
                Log.d(TAG, "Network lost")
            }
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .build()
        connectivityManager.registerNetworkCallback(request, callback!!)
    }

    fun stop() {
        callback?.let {
            try { connectivityManager.unregisterNetworkCallback(it) } catch (_: Exception) {}
        }
        callback = null
    }

    private fun isWiFi(network: Network): Boolean {
        val caps = connectivityManager.getNetworkCapabilities(network)
        return caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }
}
