package com.mirroring.android.screen.session

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException

enum class ShareErrorKind {
    UnpairedDevice,
    ProtocolRejected,
    ConnectionFailed,
}

data class ShareErrorState(
    val kind: ShareErrorKind,
    val detail: String? = null,
)

object ShareSessionStatus {
    private val _error = MutableStateFlow<ShareErrorState?>(null)
    val error: StateFlow<ShareErrorState?> = _error.asStateFlow()

    fun fail(kind: ShareErrorKind, detail: String? = null) {
        _error.value = ShareErrorState(kind, detail)
    }

    fun clear() {
        _error.value = null
    }
}

object ShareErrorClassifier {
    private val protocolRejectionCodes = setOf(
        "protocol_error",
        "negotiation_failed",
        "media_failed",
        "internal_error",
        "capture_unavailable",
        "permission_denied",
    )

    fun fromConnectionFailed(code: String): ShareErrorKind = when (code.lowercase()) {
        "unpaired_device" -> ShareErrorKind.UnpairedDevice
        in protocolRejectionCodes -> ShareErrorKind.ProtocolRejected
        else -> ShareErrorKind.ConnectionFailed
    }

    fun fromTlsConnectFailure(
        pinnedFingerprintSha256: String?,
        observedFingerprint: String?,
        error: Throwable?,
    ): ShareErrorKind {
        val pinMatched = !pinnedFingerprintSha256.isNullOrBlank() &&
            observedFingerprint != null &&
            observedFingerprint.equals(pinnedFingerprintSha256, ignoreCase = true)
        return if (isTlsHandshakeFailure(error) && pinMatched) {
            ShareErrorKind.UnpairedDevice
        } else {
            ShareErrorKind.ConnectionFailed
        }
    }

    fun fromSignalingClosed(): ShareErrorKind = ShareErrorKind.ProtocolRejected

    private fun isTlsHandshakeFailure(error: Throwable?): Boolean {
        var current = error
        while (current != null) {
            if (current is SSLHandshakeException || current is SSLException) return true
            current = current.cause
        }
        return false
    }
}
