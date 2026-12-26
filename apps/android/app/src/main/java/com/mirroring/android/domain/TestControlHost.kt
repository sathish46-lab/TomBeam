package com.mirroring.android.domain

/**
 * Shared mutable test-control state.
 *
 * Updated by the UI layer as real state changes (pairing, connection,
 * sharing). Read by [TestControlReceiver] (debug build only) to answer
 * `query` and to apply `set_mode` / `set_quality`.
 *
 * Storing a value here does NOT mean the feature is real. The receiver
 * returns result 1 only for commands that map to a real, implemented
 * feature; everything else returns 0.
 */
object TestControlHost {
    /// Current transport mode preference: "auto", "wifi", or "usb".
    var mode: String = "auto"

    /// Media transport inside Wi-Fi: "tcp", "udp", or "auto". Debug only.
    var mediaTransport: String = "tcp"

    /// Whether sharing is currently enabled (preflight passed).
    var shareEnabled: Boolean = false

    /// Current sharing status: "true", "false", or "reconnecting".
    var sharing: String = "false"

    /// Preflight status: connected, paired_offline, mac_not_running,
    /// usb_not_detected, usb_debugging_off, wifi_not_connected.
    var status: String = "paired_offline"
}
