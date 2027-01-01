package com.mirroring.android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.mirroring.android.screen.session.ClipboardSender
import com.mirroring.android.screen.session.ClipboardSyncService

class MainActivity : ComponentActivity() {

    private val clipboardSender: ClipboardSender
        get() = ClipboardSender.get(applicationContext)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            MirroringApp()
        }
        ClipboardSyncService.ensureRunningIfEnabled(applicationContext)
    }

    override fun onResume() {
        super.onResume()
        UpdateChecker.onResume(this)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        clipboardSender.onWindowFocusChanged(hasFocus)
    }
}
