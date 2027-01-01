package com.mirroring.android

import android.content.Context

enum class Appearance(val key: String) {
    System("system"),
    Dark("dark"),
    Light("light");

    companion object {
        fun fromKey(key: String?): Appearance = entries.firstOrNull { it.key == key } ?: System
    }
}

object AppearanceStore {
    private val PREFS_NAME = AppVariant.prefsAppearance
    private const val KEY_APPEARANCE = "appearance"

    fun read(context: Context): Appearance {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return Appearance.fromKey(prefs.getString(KEY_APPEARANCE, Appearance.System.key))
    }

    fun write(context: Context, appearance: Appearance) {
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_APPEARANCE, appearance.key)
            .apply()
    }
}
