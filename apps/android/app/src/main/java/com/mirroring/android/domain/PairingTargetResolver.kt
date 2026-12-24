package com.mirroring.android.domain

import com.mirroring.android.network.QrPayload
import com.mirroring.android.usb.UsbTunnelManager

/** A discovered Mac on the local network. */
data class DiscoveredMac(
    val macDeviceId: String?,
    val host: String,
    val port: Int,
)

/** Where and how the phone should reach the Mac's TLS signaling server. */
data class PairingTarget(
    val host: String,
    val port: Int,
    val macDeviceId: String,
)

/**
 * Chooses the signaling destination for a pairing attempt.
 *
 * USB (`adb reverse`) wins when active because it is more reliable than Wi-Fi.
 * Manual check-code entry has no Mac device id in the payload, so it is filled
 * in from discovery when available; over USB it is derived from the observed
 * server certificate after the TLS handshake.
 */
object PairingTargetResolver {
    fun resolve(
        payload: QrPayload,
        services: Collection<DiscoveredMac>,
        usbHost: String,
    ): PairingTarget? {
        val useUsb = usbHost.isNotEmpty()
        val payloadMacId = payload.macDeviceId.takeIf { it.isNotEmpty() }
        val service = if (payloadMacId != null) {
            services.firstOrNull { it.macDeviceId == payloadMacId }
        } else {
            services.firstOrNull { it.macDeviceId != null } ?: services.firstOrNull()
        }
        val host = if (useUsb) usbHost else service?.host.orEmpty()
        val port = if (useUsb) UsbTunnelManager.TLS_SERVER_PORT else service?.port ?: 0
        val macDeviceId = payloadMacId ?: service?.macDeviceId.orEmpty()

        if (host.isEmpty() || port <= 0) return null
        // For QR payloads the Mac id is always known. Manual entry over USB can
        // derive it from the server certificate during the handshake.
        if (macDeviceId.isEmpty() && !(useUsb && payloadMacId == null)) return null
        return PairingTarget(host = host, port = port, macDeviceId = macDeviceId)
    }
}
