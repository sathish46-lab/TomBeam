package com.mirroring.android.screen.session

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.Intent
import android.os.Bundle
import android.util.Log
import android.widget.Toast
import com.mirroring.android.R
import com.mirroring.android.network.ClipboardFormat

/// Transparent activity launched from the share sheet or text selection
/// ("Send to Mac"). Reads the shared content and sends it to the Mac via the
/// app-scoped ClipboardSender, then finishes.
class ClipboardSendActivity : Activity() {
    companion object {
        private const val TAG = "ClipboardSendActivity"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val formats = try {
            extractFormats()
        } catch (e: Exception) {
            Log.e(TAG, "Clipboard payload read failed: ${e.javaClass.simpleName}")
            emptyList()
        }
        if (formats.isEmpty()) {
            Log.w(TAG, "No clipboard content to send")
            Toast.makeText(applicationContext, R.string.clipboard_toast_nothing, Toast.LENGTH_SHORT).show()
            finish()
            return
        }
        ClipboardSyncService.ensureRunningIfEnabled(applicationContext)
        ClipboardSender.get(applicationContext).sendFormats(formats) { outcome ->
            Log.i(TAG, "Clipboard send outcome=$outcome formats=${formats.size}")
            Toast.makeText(applicationContext, outcome.messageRes(), Toast.LENGTH_SHORT).show()
        }
        finish()
    }

    private fun extractFormats(): List<ClipboardFormat> {
        val intent = intent
        if (intent?.action == Intent.ACTION_PROCESS_TEXT) {
            val selected = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            if (selected.isNullOrEmpty()) return emptyList()
            return listOf(
                ClipboardPayloadPolicy.format("text/plain", selected.toByteArray(Charsets.UTF_8))
            )
        }

        val clip: ClipData? = try {
            intent?.clipData
        } catch (e: Exception) {
            null
        }
        val text = intent?.getStringExtra(Intent.EXTRA_TEXT)
        val html = intent?.getStringExtra(Intent.EXTRA_HTML_TEXT)
        val formats = mutableListOf<ClipboardFormat>()

        if (clip != null && clip.itemCount > 0 && clip.description.hasMimeType("image/png")) {
            val item = clip.getItemAt(0)
            if (clip.description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) != true) {
                item.uri?.let { uri ->
                    try {
                        contentResolver.openInputStream(uri)?.use { input ->
                            val data = ClipboardPayloadPolicy.readLimited(input, ClipboardTransferLimits.maxImageBytes)
                            if (data.size <= ClipboardTransferLimits.maxImageBytes) {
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
            val sensitive = clip.description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true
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
        return formats
    }
}
