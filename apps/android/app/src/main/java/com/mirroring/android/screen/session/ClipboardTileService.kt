package com.mirroring.android.screen.session

import android.content.Context
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log

/// Quick Settings tile for one-tap clipboard sync toggle.
class ClipboardTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val prefs = getSharedPreferences("com.mirroring.android.prefs", Context.MODE_PRIVATE)
        val enabled = prefs.getBoolean("clipboard_send_enabled", false)
        qsTile.state = if (enabled) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
    }

    override fun onClick() {
        super.onClick()
        val prefs = getSharedPreferences("com.mirroring.android.prefs", Context.MODE_PRIVATE)
        val enabled = !prefs.getBoolean("clipboard_send_enabled", false)
        prefs.edit().putBoolean("clipboard_send_enabled", enabled).apply()
        qsTile.state = if (enabled) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        Log.i("ClipboardTileService", "Clipboard sync tile toggled: $enabled")
    }
}
