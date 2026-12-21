package com.mirroring.android.ui.state

enum class DeviceStatus { Online, Connected, Offline, Paired }

data class DeviceSummary(
    val id: String,
    val name: String,
    val status: DeviceStatus,
)

sealed interface HomeUiState {
    data object Empty : HomeUiState
    data object Loading : HomeUiState
    data object Error : HomeUiState
    data class Connected(val devices: List<DeviceSummary>) : HomeUiState
}

enum class PairErrorKind { CameraDenied, ExpiredCode, InvalidCode, Locked, Failed }

sealed interface PairUiState {
    data object Empty : PairUiState
    data object Loading : PairUiState
    data class Error(val kind: PairErrorKind) : PairUiState
    data class Connected(val macName: String) : PairUiState
}

enum class MirroringMode { Sharing, Viewing }

enum class MirroringErrorKind { ConnectionFailed, ConsentDenied }

data class DebugStats(
    val fps: Int,
    val bitrateMbps: Double,
    val rttMs: Int,
)

data class PairedShareInfo(
    val host: String,
    val port: Int,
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
