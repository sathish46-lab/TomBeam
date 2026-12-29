package com.mirroring.android.screen.session

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.os.Bundle
import android.util.Log
import com.mirroring.android.network.ClipboardFormat

/// Transparent activity launched from the share sheet. Reads the shared
/// content from the Intent and sends it to the Mac via ClipboardSender,
/// then finishes.
class ClipboardSendActivity : Activity() {
    companion object {
        private const val TAG = "ClipboardSendActivity"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            sendClip()
        } catch (e: Exception) {
            Log.e(TAG, "Clipboard send failed: ${e.javaClass.simpleName}")
        }
        finish()
    }

    private fun sendClip() {
        val clip: ClipData? = try {
            intent.clipData
        } catch (e: Exception) {
            null
        }
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        val html = intent.getStringExtra(Intent.EXTRA_HTML_TEXT)
        val formats = mutableListOf<ClipboardFormat>()

        if (clip != null && clip.itemCount > 0 && clip.description.hasMimeType("image/png")) {
            val item = clip.getItemAt(0)
            if (clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE", false) != true) {
                item.uri?.let { uri ->
                    try {
                        contentResolver.openInputStream(uri)?.use { input ->
                            val data = ClipboardPayloadPolicy.readLimited(input, 10_485_760)
                            if (data.size <= 10_485_760) {
                                val mime = contentResolver.getType(uri)?.lowercase() ?: "image/png"
                                formats.add(ClipboardPayloadPolicy.format(mime, data))
                            }
                        }
                    } catch (e: Exception) {
                        Log.w(TAG, "Image read failed: ${e.javaClass.simpleName}")
                    }
                }
            }
        } else if (clip != null && clip.itemCount > 0) {
            val item = clip.getItemAt(0)
            val sensitive = clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE", false) == true
            if (!sensitive) {
                item.text?.toString()?.takeIf { it.isNotEmpty() }?.let { value ->
                    val data = value.toByteArray(Charsets.UTF_8)
                    formats.add(ClipboardPayloadPolicy.format("text/plain", data))
                }
                item.htmlText?.toString()?.takeIf { it.isNotEmpty() }?.let { value ->
                    val data = value.toByteArray(Charsets.UTF_8)
                    formats.add(ClipboardPayloadPolicy.format("text/html", data))
                }
            }
        } else {
            text?.takeIf { it.isNotEmpty() }?.let { value ->
                val data = value.toByteArray(Charsets.UTF_8)
                formats.add(ClipboardPayloadPolicy.format("text/plain", data))
            }
            html?.takeIf { it.isNotEmpty() }?.let { value ->
                val data = value.toByteArray(Charsets.UTF_8)
                formats.add(ClipboardPayloadPolicy.format("text/html", data))
            }
        }
        if (formats.isEmpty()) {
            Log.w(TAG, "No clipboard content to send")
            return
        }

        ClipboardSender(applicationContext).sendFormats(formats)
        Log.i(TAG, "Share-sheet clipboard sent formats=${formats.size}")
    }
}
