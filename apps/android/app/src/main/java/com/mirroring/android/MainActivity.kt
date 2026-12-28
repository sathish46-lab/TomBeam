package com.mirroring.android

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
        clipboardSender = ClipboardSender(this)
        setContent {
            MirroringApp()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        clipboardSender.onWindowFocusChanged(hasFocus)
    }
}
