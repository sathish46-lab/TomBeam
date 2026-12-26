package com.mirroring.android.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.mirroring.android.domain.TestControlHost
import com.mirroring.android.screen.session.ShareSession
import com.mirroring.android.usb.TransportMode
import com.mirroring.android.usb.TransportModeStore

private const val TAG = "MirroringTest"

/**
 * Debug-only broadcast receiver for test control.
 *
 * Commands are sent via:
 *   adb shell am broadcast -n com.mirroring.android/.debug.TestControlReceiver --es cmd <name> ...
 *
 * Returns result code 1 only when the command maps to a real, implemented
 * feature and the value was actually applied. Otherwise returns 0.
 *
 * This receiver CANNOT:
 *   - Start capture or bypass screen-capture consent
 *   - Change pairing or skip TLS
 *   - Start sharing on its own
 */
class TestControlReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val cmd = intent?.getStringExtra("cmd") ?: run {
            setResultCode(0)
            return
        }

        when (cmd) {
            "set_mode" -> handleSetMode(context, intent)
            "set_media" -> handleSetMedia(intent)
            "set_quality" -> handleSetQuality(intent)
            "query" -> handleQuery(context)
            else -> setResultCode(0)
        }
    }

    private fun handleSetMode(context: Context, intent: Intent?) {
        val mode = intent?.getStringExtra("mode") ?: run {
            setResultCode(0)
            return
        }
        val transport = when (mode) {
            "auto" -> TransportMode.AUTO
            "wifi" -> TransportMode.WIFI
            "usb" -> TransportMode.USB
            else -> null
        }
        if (transport == null) {
            setResultCode(0)
            return
        }
        TransportModeStore.write(context, transport)
        setResultCode(1)
    }

    private fun handleSetMedia(intent: Intent?) {
        val media = intent?.getStringExtra("media") ?: run {
            setResultCode(0)
            return
        }
        when (media) {
            "tcp", "udp", "auto" -> {
                TestControlHost.mediaTransport = media
                setResultCode(1)
            }
            else -> setResultCode(0)
        }
    }

    private fun handleSetQuality(intent: Intent?) {
        val res = intent?.getStringExtra("res")
        val fps = intent?.getIntExtra("fps", -1)
        // No quality control exists yet. Return 0 (TESTCONTRACT.md).
        setResultCode(0)
    }

    private fun handleQuery(context: Context) {
        val store = com.mirroring.android.domain.PairingStore(context = context)
        val shareEnabled = store.pairedDevicesSnapshot.isNotEmpty()
        val sharing = ShareSession.isSharing()
        val mode = TestControlHost.mode
        val status = if (sharing) "connected" else "paired_offline"
        TestControlHost.shareEnabled = shareEnabled
        TestControlHost.sharing = if (sharing) "true" else "false"
        Log.i(TAG, "TESTSTATE mode=$mode media=${TestControlHost.mediaTransport} status=$status share_enabled=$shareEnabled sharing=${if (sharing) "true" else "false"}")
        setResultCode(1)
    }

    companion object {
        const val ACTION = "com.mirroring.android.debug.TEST_CONTROL"
    }
}
