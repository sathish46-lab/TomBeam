package com.mirroring.android

import android.content.Context
import android.content.SharedPreferences
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.mirroring.android.screen.session.ClipboardSender

class MainActivity : ComponentActivity() {

    private lateinit var clipboardSender: ClipboardSender

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val prefs: SharedPreferences = getSharedPreferences("com.mirroring.android.prefs", Context.MODE_PRIVATE)
        clipboardSender = ClipboardSender(this)
        clipboardSender.setEnabled(prefs.getBoolean("clipboard_enabled", false))
        setContent {
            MirroringApp()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        clipboardSender.onWindowFocusChanged(hasFocus)
    }
}
