import CoreGraphics
import Foundation

enum DeviceStatus {
    case online
    case connected
    case offline
    case paired
}

struct DeviceSummary: Identifiable, Equatable {
    let id: String
    let name: String
    let status: DeviceStatus
}

enum HomeUiState {
    case empty
    case loading
    case error
    case connected([DeviceSummary])
}

enum MacPairErrorKind {
    case creationFailed
    case locked
    case identityChanged
}

struct PairingCode: Equatable {
    let payload: String
    let expiresAt: Date
}

enum MacPairUiState {
    case empty
    case loading
    case active(PairingCode)
    case error(MacPairErrorKind)
    case connected
}

enum MirroringSessionMode {
    case viewingPhone
    case sharingMac
}

enum ScreenRecordingPermission {
    case granted
    case denied
    case notDetermined
}

enum MirroringErrorKind {
    case connectionFailed
    case screenRecordingDenied
}

struct DebugStats: Equatable {
    let fps: Int
    let bitrateMbps: Double
    let rttMs: Int
    let framesPerSecond: Int
}

struct MirroringSession: Equatable {
    let mode: MirroringSessionMode
    let peerName: String
    var recordingPermission: ScreenRecordingPermission = .notDetermined
    var stats: DebugStats? = nil
}

enum MirroringUiState {
    case empty
    case loading
    case error(MirroringErrorKind)
    case connected(MirroringSession)
}

enum MirroringWindowUiState {
    case empty
    case connecting(peerName: String)
    case receiving(peerName: String, aspectRatio: CGFloat, framesPerSecond: Int, stats: DebugStats?)
    case lost(peerName: String)
    case error(String)
}
