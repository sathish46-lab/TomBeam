package com.mirroring.android.domain

import com.mirroring.android.network.QrPayload
import com.mirroring.android.usb.UsbTunnelManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotNull
import org.junit.Test

class PairingTargetResolverTest {
    private val token = "a".repeat(43)
    private val fingerprint = "ab".repeat(32)
    private val macId = "1234567890abcdef1234567890abcdef"

    private fun qrPayload() = QrPayload(
        v = 1,
        macDeviceId = macId,
        fingerprintSha256 = fingerprint,
        token = token,
        expiresAt = "2026-12-23T12:00:00Z",
    )

    private fun manualPayload() = QrPayload(
        v = 1,
        macDeviceId = "",
        fingerprintSha256 = "",
        token = "123456789",
        expiresAt = "2026-12-23T12:00:00Z",
    )

    @Test
    fun qrPairingPrefersUsbTunnelWhenActive() {
        val target = PairingTargetResolver.resolve(
            payload = qrPayload(),
            services = listOf(DiscoveredMac(macId, "192.168.1.10", 18080)),
            usbHost = "127.0.0.1",
        )
        assertNotNull(target)
        assertEquals("127.0.0.1", target!!.host)
        assertEquals(UsbTunnelManager.TLS_SERVER_PORT, target.port)
        assertEquals(macId, target.macDeviceId)
    }

    @Test
    fun qrPairingUsesMatchingDiscoveredServiceOnWifi() {
        val target = PairingTargetResolver.resolve(
            payload = qrPayload(),
            services = listOf(
                DiscoveredMac("other-mac", "192.168.1.11", 18080),
                DiscoveredMac(macId, "192.168.1.10", 19000),
            ),
            usbHost = "",
        )
        assertEquals(PairingTarget("192.168.1.10", 19000, macId), target)
    }

    @Test
    fun qrPairingFailsWithoutUsbOrMatchingService() {
        assertNull(
            PairingTargetResolver.resolve(
                payload = qrPayload(),
                services = listOf(DiscoveredMac("other-mac", "192.168.1.11", 18080)),
                usbHost = "",
            ),
        )
    }

    @Test
    fun manualPairingOverUsbDoesNotRequireDiscovery() {
        val target = PairingTargetResolver.resolve(
            payload = manualPayload(),
            services = emptyList(),
            usbHost = "127.0.0.1",
        )
        assertNotNull(target)
        assertEquals("127.0.0.1", target!!.host)
        assertEquals(UsbTunnelManager.TLS_SERVER_PORT, target.port)
        assertEquals("", target.macDeviceId)
    }

    @Test
    fun manualPairingOnWifiUsesDiscoveryIdentity() {
        val target = PairingTargetResolver.resolve(
            payload = manualPayload(),
            services = listOf(DiscoveredMac(macId, "192.168.1.10", 18080)),
            usbHost = "",
        )
        assertEquals(PairingTarget("192.168.1.10", 18080, macId), target)
    }

    @Test
    fun manualPairingFailsWithoutUsbOrDiscoveredMacId() {
        assertNull(
            PairingTargetResolver.resolve(
                payload = manualPayload(),
                services = emptyList(),
                usbHost = "",
            ),
        )
        assertNull(
            PairingTargetResolver.resolve(
                payload = manualPayload(),
                services = listOf(DiscoveredMac(null, "192.168.1.10", 18080)),
                usbHost = "",
            ),
        )
    }
}
