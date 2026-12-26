package com.mirroring.android.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.mirroring.android.domain.TestControlHost
import com.mirroring.android.screen.session.ShareSession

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
            "set_mode" -> handleSetMode(intent)
            "set_quality" -> handleSetQuality(intent)
            "query" -> handleQuery(context)
            else -> setResultCode(0)
        }
    }

    private fun handleSetMode(intent: Intent?) {
        val mode = intent?.getStringExtra("mode") ?: run {
            setResultCode(0)
            return
        }
        // Only "auto" and "wifi" are real modes today. "usb" returns 0
        // until the USB media path exists (TESTCONTRACT.md).
        when (mode) {
            "auto", "wifi" -> {
                TestControlHost.mode = mode
                setResultCode(1)
            }
            "usb" -> setResultCode(0)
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
        val sharing = ShareSession.isSharing()
        val mode = TestControlHost.mode
        val status = if (sharing) "connected" else "paired_offline"
        Log.i(TAG, "TESTSTATE mode=$mode status=$status share_enabled=$sharing sharing=${if (sharing) "true" else "false"}")
        setResultCode(1)
    }

    companion object {
        const val ACTION = "com.mirroring.android.debug.TEST_CONTROL"
    }
}
