package com.mirroring.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.mirroring.android.screen.session.ClipboardSender

class MainActivity : ComponentActivity() {

    private val TAG = "MainActivity"
    private lateinit var clipboardSender: ClipboardSender
    private lateinit var syncReceiver: BroadcastReceiver

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        clipboardSender = ClipboardSender(this)
        setContent {
            MirroringApp()
        }
        // Trigger clipboard sync on app start
        Log.i(TAG, "=== isEnabled=${clipboardSender.isEnabled} ===")
        if (clipboardSender.isEnabled) {
            Log.i("MainActivity", "=== Calling clipboardSender.syncClipboard() ===")
            clipboardSender.syncClipboard()
            Log.i("MainActivity", "=== AFTER syncClipboard() ===")
        } else {
            Log.i(TAG, "=== Clipboard disabled ===")
        }
    }

    override fun onResume() {
        super.onResume()
        UpdateChecker.onResume(this)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        Log.i(TAG, "onWindowFocusChanged: hasFocus=$hasFocus")
        clipboardSender.onWindowFocusChanged(hasFocus)
    }

    override fun onDestroy() {
        super.onDestroy()
        try { unregisterReceiver(syncReceiver) } catch (e: Exception) {}
    }
}
