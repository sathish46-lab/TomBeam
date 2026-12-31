package com.mirroring.android.ui.state

enum class DeviceStatus { Online, Connected, Offline, Paired }

data class DeviceSummary(
    val id: String,
    val name: String,
    val status: DeviceStatus,
    val transports: List<String> = emptyList(),
)

sealed interface HomeUiState {
    data object Empty : HomeUiState
    data object Loading : HomeUiState
    data object Error : HomeUiState
    data class Connected(val devices: List<DeviceSummary>) : HomeUiState
}

enum class PairErrorKind { CameraDenied, ExpiredCode, InvalidCode, Locked, IdentityChanged, Failed }

sealed interface PairUiState {
    data object Empty : PairUiState
    data object Loading : PairUiState
    data class Error(val kind: PairErrorKind) : PairUiState
    data class Connected(val macName: String, val checkCode: String) : PairUiState
    /// Waiting for the user to confirm the Mac's certificate fingerprint
    /// observed during the TLS handshake (manual check-code entry only).
    data class VerifyingFingerprint(val observedFingerprint: String) : PairUiState
}

enum class MirroringMode { Sharing, Viewing }

enum class MirroringErrorKind { ConnectionFailed, ConsentDenied }

class DebugStats(
    var fps: Int = 0,
    var bitrateMbps: Double = 0.0,
    var rttMs: Int = 0,
    var framesPerSecond: Int = 0,
)

data class PairedShareInfo(
    val host: String,
    val port: Int,
    val mediaHost: String,
    val macDeviceId: String,
    val deviceId: String,
    val deviceName: String,
    val fingerprint: String,
)

sealed interface MirroringUiState {
    data class Empty(val mode: MirroringMode) : MirroringUiState
    data class Loading(val mode: MirroringMode, val peerName: String) : MirroringUiState
    data class Error(val mode: MirroringMode, val kind: MirroringErrorKind) : MirroringUiState
    data class Connected(
        val mode: MirroringMode,
        val peerName: String,
        val stats: DebugStats? = null,
        val videoAspectRatio: Float? = null,
    ) : MirroringUiState
}
