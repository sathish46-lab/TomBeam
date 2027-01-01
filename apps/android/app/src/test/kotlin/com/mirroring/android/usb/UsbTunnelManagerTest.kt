package com.mirroring.android.usb

import com.mirroring.android.AppVariant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private class FakeProbe : PortProbe {
    var result = false
    var lastHost: String? = null
    var lastPort: Int = -1
    override fun probe(host: String, port: Int, timeoutMs: Int): Boolean {
        lastHost = host
        lastPort = port
        return result
    }
}

class UsbTunnelManagerTest {

    @Test
    fun activeTunnelSignalsLoopbackHost() {
        val probe = FakeProbe().apply { result = true }
        val mgr = UsbTunnelManager(port = UsbTunnelManager.TLS_SERVER_PORT, probe = probe)

        assertTrue(mgr.isTunnelActive())
        assertEquals("127.0.0.1", mgr.signalingHost())
        assertEquals("127.0.0.1", probe.lastHost)
        assertEquals(UsbTunnelManager.TLS_SERVER_PORT, probe.lastPort)
    }

    @Test
    fun inactiveTunnelSignalsEmptyHost() {
        val probe = FakeProbe().apply { result = false }
        val mgr = UsbTunnelManager(probe = probe)

        assertFalse(mgr.isTunnelActive())
        assertEquals("", mgr.signalingHost())
    }

    @Test
    fun defaultPortMatchesMac() {
        assertEquals(if (AppVariant.isDev) 18090 else 18080, UsbTunnelManager.TLS_SERVER_PORT)
    }

    @Test
    fun isLoopbackRecognizesLoopbackAddresses() {
        assertTrue(UsbTunnelManager.isLoopback("127.0.0.1"))
        assertTrue(UsbTunnelManager.isLoopback("::1"))
        assertTrue(UsbTunnelManager.isLoopback("localhost"))
        assertTrue(UsbTunnelManager.isLoopback("LOCALHOST"))
        assertFalse(UsbTunnelManager.isLoopback("192.168.1.5"))
        assertFalse(UsbTunnelManager.isLoopback(""))
        assertFalse(UsbTunnelManager.isLoopback("10.0.0.9"))
    }
}
