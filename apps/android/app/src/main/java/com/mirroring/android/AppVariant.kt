package com.mirroring.android

object AppVariant {
    val isDev: Boolean = BuildConfig.MIRRORING_DEV
    val displayName: String = if (isDev) "Mirroring Dev" else "Mirroring"

    val prefsMain: String = if (isDev) "com.mirroring.android.dev.prefs" else "com.mirroring.android.prefs"
    val prefsAppearance: String = if (isDev) "mirroring_dev_prefs" else "mirroring_prefs"
    val prefsPairing: String = if (isDev) "mirroring_dev_pairing" else "mirroring_pairing"
    val prefsSettings: String = if (isDev) "mirroring_dev_settings" else "mirroring_settings"
    val prefsUpdates: String = if (isDev) "update_checker_dev" else "update_checker"

    val keystoreAlias: String = if (isDev) "mirroring_tls_key_dev" else "mirroring_tls_key"

    val signalingPort: Int = if (isDev) 18090 else 18080
    val usbMediaPort: Int = if (isDev) 18091 else 18081
    val bonjourServiceType: String = if (isDev) "_mirroring-dev._tcp" else "_mirroring._tcp"
    val phonePresenceServiceType: String = if (isDev) "_mirr-phone-dev._tcp" else "_mirroring-phone._tcp"
    val phonePresenceServiceName: String = if (isDev) "Mirroring Dev Phone" else "Mirroring Phone"
}
