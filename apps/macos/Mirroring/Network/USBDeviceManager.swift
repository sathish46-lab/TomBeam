import Foundation
import os

/// Discovers Android devices attached over USB and maintains an `adb reverse`
/// tunnel from each authorized device to the Mac's TLS signaling server so the
/// phone can reach `127.0.0.1:<port>` even without Wi-Fi.
///
/// USB is purely a transport underneath the existing TLS/WebSocket signaling:
/// pairing and mutual TLS are unchanged. The phone still authenticates with its
/// pinned client certificate and the Mac still authorizes only paired
/// fingerprints, whether the connection arrives over Wi-Fi (NSD) or USB
/// (`127.0.0.1`).
final class USBDeviceManager: NSObject, ObservableObject {
    static let log = OSLog(subsystem: "com.mirroring.macos", category: "USBDeviceManager")

    /// Port the TLSServer listens on; the adb reverse tunnel targets this port.
    static let tunnelPort: Int = TLSServer.defaultPort
    /// Fixed port for mutual-TLS TCP media over the adb reverse USB tunnel.
    static let usbMediaPort: Int = AppVariant.usbMediaPort

    /// A USB-attached Android device and its reverse-tunnel state.
    struct USBDevice: Identifiable, Equatable {
        let id: String
        let serial: String
        let state: AdbDeviceState
        var reverseTunnelActive: Bool
        var model: String? = nil
    }

    enum AdbDeviceState: String, Equatable {
        case device      = "device"
        case unauthorized = "unauthorized"
        case offline     = "offline"
        case unknown     = "unknown"
    }

    @Published private(set) var devices: [USBDevice] = []
    @Published private(set) var reverseTunnelActive = false
    @Published private(set) var isAdbAvailable = false

    private let adbPath: String?
    private let client: AdbClient
    private var trackTask: Task<Void, Never>?
    private let stateQueue = DispatchQueue(label: "com.mirroring.macos.usb.state")
    private var reverseSerials: Set<String> = []

    init(adbPath: String? = nil, client: AdbClient? = nil, discoveryEnabled: Bool = true) {
        self.adbPath = discoveryEnabled ? (adbPath ?? Self.locateAdb()) : nil
        self.client = client ?? DefaultAdbClient()
        self.isAdbAvailable = self.adbPath != nil
        super.init()
        if self.adbPath != nil {
            startTracking()
        } else {
            os_log("USBDeviceManager: adb not found — USB discovery unavailable",
                   log: Self.log, type: .info)
        }
    }

    deinit {
        stopTracking()
    }

    /// Starts `adb track-devices` and updates `devices` as state changes arrive.
    func startTracking() {
        guard let adbPath = adbPath, trackTask == nil else { return }
        os_log("USBDeviceManager: starting adb track-devices (%{public}@)",
               log: Self.log, type: .info, adbPath)
        trackTask = Task { [weak self] in
            guard let self else { return }
            self.client.runTrackDevices(adbPath: adbPath) { [weak self] serial, state in
                guard let self else { return }
                Task { @MainActor in
                    self.applyDeviceEvent(serial: serial, state: state)
                }
            }
        }
    }

    func stopTracking() {
        trackTask?.cancel()
        trackTask = nil
        client.stopTrackDevices()
    }

    /// Establishes `adb -s <serial> reverse tcp:<port> tcp:<port>` so
    /// `127.0.0.1:<port>` on the phone tunnels to this Mac's TLSServer.
    ///
    /// `adb track-devices` may report a transport-prefixed serial (e.g.
    /// `00170008634A8000305`) that `adb -s` rejects, so we resolve the
    /// canonical serial from `adb devices` before issuing the reverse command.
    func establishReverse(for serial: String) {
        let already = stateQueue.sync { reverseSerials.contains(serial) }
        guard !already, let adbPath = adbPath else { return }
        guard let canonical = canonicalSerial(for: serial) else {
            os_log("USBDeviceManager: no canonical adb serial for %{public}@ — skipping reverse",
                   log: Self.log, type: .error, serial)
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let sigOk = self.client.runReverse(adbPath: adbPath, serial: canonical, port: Self.tunnelPort)
            let mediaOk = self.client.runReverse(adbPath: adbPath, serial: canonical, port: Self.usbMediaPort)
            let ok = sigOk && mediaOk
            self.stateQueue.async {
                self.reverseSerials.insert(serial)
                let active = !self.reverseSerials.isEmpty
                DispatchQueue.main.async {
                    self.reverseTunnelActive = active
                    self.updateDeviceReverse(serial: serial, active: ok)
                }
            }
            os_log("USBDeviceManager: reverse tcp:%d & tcp:%d for %s (canonical %s) -> %{public}@",
                   log: Self.log, type: .info, Self.tunnelPort, Self.usbMediaPort, serial, canonical, ok ? "ok" : "failed")
        }
    }

    func removeReverse(for serial: String) {
        guard let adbPath = adbPath else { return }
        let canonical = canonicalSerial(for: serial) ?? serial
        _ = client.runReverseRemove(adbPath: adbPath, serial: canonical, port: Self.tunnelPort)
        _ = client.runReverseRemove(adbPath: adbPath, serial: canonical, port: Self.usbMediaPort)
        stateQueue.async {
            self.reverseSerials.remove(serial)
            let active = !self.reverseSerials.isEmpty
            DispatchQueue.main.async {
                self.reverseTunnelActive = active
                self.updateDeviceReverse(serial: serial, active: false)
            }
        }
    }

    /// Returns true when an adb device entry is attached over a physical USB
    /// bus. Wireless-debugging entries have mDNS serials
    /// (`_adb-tls-connect._tcp`) or `host:port` serials; emulators are not USB.
    static func isUSBTransport(serial: String, detailTokens: [String] = []) -> Bool {
        if detailTokens.contains(where: { $0.hasPrefix("usb:") }) { return true }
        let lower = serial.lowercased()
        if lower.contains("_adb-tls-connect._tcp") || lower.contains("_adb._tcp") { return false }
        if lower.contains(":") { return false }
        if lower.hasPrefix("emulator-") { return false }
        return true
    }

    /// Resolves a `track-devices` serial to the canonical serial accepted by
    /// `adb -s`. Only physical USB devices are eligible so a wireless-debugging
    /// device is never tunneled (or listed as a USB device).
    private func canonicalSerial(for trackSerial: String) -> String? {
        guard let adbPath else { return nil }
        let devices = client.runDevices(adbPath: adbPath)
        for device in devices where device.state == "device" && device.isUsb {
            if device.serial == trackSerial ||
                trackSerial.hasSuffix(device.serial) ||
                device.serial.hasSuffix(trackSerial) {
                return device.serial
            }
        }
        return nil
    }

    private func deviceInfo(for serial: String) -> (isUsb: Bool, model: String?) {
        guard let adbPath else { return (Self.isUSBTransport(serial: serial), nil) }
        let devices = client.runDevices(adbPath: adbPath)
        if let match = devices.first(where: {
            $0.serial == serial || serial.hasSuffix($0.serial) || $0.serial.hasSuffix(serial)
        }) {
            return (match.isUsb, match.model)
        }
        return (Self.isUSBTransport(serial: serial), nil)
    }

    /// A phone paired with the Mac stores the Android `Build.MODEL` as its name,
    /// which matches the `model:` field from `adb devices -l`.
    static func isSameDevice(usbModel: String?, pairedName: String) -> Bool {
        guard let usbModel = usbModel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !usbModel.isEmpty else { return false }
        let name = pairedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && usbModel.compare(name, options: .caseInsensitive) == .orderedSame
    }

    private func applyDeviceEvent(serial: String, state: AdbDeviceState) {
        os_log("USBDeviceManager: device event serial=%{public}@ state=%{public}@",
               log: Self.log, type: .info, serial, state.rawValue)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let info = self.deviceInfo(for: serial)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.devices.removeAll { $0.serial == serial }
                guard info.isUsb else {
                    os_log("USBDeviceManager: ignoring non-USB adb transport serial=%{public}@",
                           log: Self.log, type: .info, serial)
                    if state == .device {
                        // A stale reverse tunnel from an earlier run would make
                        // the phone think it is on USB; remove it.
                        self.removeReverse(for: serial)
                    }
                    return
                }
                let device = USBDevice(id: serial, serial: serial, state: state,
                                       reverseTunnelActive: false, model: info.model)
                self.devices.append(device)
                switch state {
                case .device:
                    // Always (re)establish the reverse tunnel when the device is
                    // authorized again. `reverseSerials` can be stale after a USB
                    // flap/adb restart, so don't skip based on it alone.
                    self.removeReverse(for: serial)
                    self.establishReverse(for: serial)
                case .unauthorized, .offline, .unknown:
                    self.removeReverse(for: serial)
                }
            }
        }
    }

    private func updateDeviceReverse(serial: String, active: Bool) {
        guard let idx = devices.firstIndex(where: { $0.serial == serial }) else { return }
        devices[idx].reverseTunnelActive = active
    }

    // MARK: - adb location

    /// Locates the `adb` executable: bundled resource first, then common SDK
    /// locations.
    static func locateAdb() -> String? {
        let candidates: [String] = [
            Bundle.main.resourcePath.map { "\($0)/adb" },
            "/opt/homebrew/bin/adb",
            "\(NSHomeDirectory())/Library/Android/sdk/platform-tools/adb",
            "/usr/local/bin/adb",
        ].compactMap { $0 }

        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            os_log("USBDeviceManager: located adb at %{public}@", log: Self.log, type: .info, candidate)
            return candidate
        }
        return nil
    }
}

/// Contract for adb process execution so the manager can be tested without a
/// real adb binary or Android device.
protocol AdbClient: AnyObject {
    func runTrackDevices(adbPath: String,
                         outputHandler: @escaping (String, USBDeviceManager.AdbDeviceState) -> Void)
    func stopTrackDevices()
    func runReverse(adbPath: String, serial: String, port: Int) -> Bool
    func runReverseRemove(adbPath: String, serial: String, port: Int) -> Bool
    /// Returns device entries from `adb devices -l`, with `isUsb` reflecting
    /// whether the transport is a physical USB bus (not wireless debugging).
    func runDevices(adbPath: String) -> [(serial: String, state: String, isUsb: Bool, model: String?)]
}

/// Parses the length-prefixed `adb track-devices` stream:
/// 4 ASCII hex length digits followed by a payload of `serial\tstate` lines.
struct TrackDevicesParser {
    private var buffer = Data()

    mutating func reset() {
        buffer.removeAll()
    }

    mutating func append(_ data: Data) -> [(serial: String, state: USBDeviceManager.AdbDeviceState)] {
        buffer.append(data)
        var events: [(serial: String, state: USBDeviceManager.AdbDeviceState)] = []
        while buffer.count >= 4 {
            let header = String(decoding: buffer.prefix(4), as: UTF8.self)
            guard let length = Int(header, radix: 16), length >= 0 else {
                buffer.removeAll()
                break
            }
            guard buffer.count >= 4 + length else { break }
            let payloadStart = buffer.startIndex + 4
            let payloadEnd = payloadStart + length
            let payload = String(decoding: buffer[payloadStart..<payloadEnd], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex..<payloadEnd)
            for line in payload.split(separator: "\n", omittingEmptySubsequences: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let serial: String
                let state: String
                if let tab = trimmed.firstIndex(of: "\t") {
                    serial = String(trimmed[..<tab]).trimmingCharacters(in: .whitespaces)
                    state = String(trimmed[trimmed.index(after: tab)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                    guard parts.count >= 2 else { continue }
                    serial = String(parts[0])
                    state = String(parts[1])
                }
                events.append((serial, Self.parseState(state)))
            }
        }
        return events
    }

    static func parseState(_ s: String) -> USBDeviceManager.AdbDeviceState {
        switch s.lowercased() {
        case "device": return .device
        case "unauthorized": return .unauthorized
        case "offline": return .offline
        default: return .unknown
        }
    }
}

/// Production adb client backed by `Process`.
final class DefaultAdbClient: AdbClient {
    private var trackProcess: Process?
    private var trackPipe: Pipe?
    private var trackParser = TrackDevicesParser()

    func runTrackDevices(adbPath: String,
                         outputHandler: @escaping (String, USBDeviceManager.AdbDeviceState) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = ["track-devices"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        trackProcess = process
        trackPipe = pipe
        trackParser.reset()

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            for event in self.trackParser.append(data) {
                outputHandler(event.serial, event.state)
            }
        }

        process.terminationHandler = { [weak self] _ in
            self?.trackProcess = nil
            self?.trackPipe = nil
        }

        do {
            try process.run()
        } catch {
            os_log("USBDeviceManager: failed to run adb track-devices: %{public}@",
                   log: USBDeviceManager.log, type: .error, String(describing: error))
        }
    }

    func stopTrackDevices() {
        trackProcess?.terminate()
        trackProcess = nil
        trackPipe = nil
        trackParser.reset()
    }

    func runReverse(adbPath: String, serial: String, port: Int) -> Bool {
        runAdb(adbPath, arguments: ["-s", serial, "reverse", "tcp:\(port)", "tcp:\(port)"])
    }

    func runReverseRemove(adbPath: String, serial: String, port: Int) -> Bool {
        runAdb(adbPath, arguments: ["-s", serial, "reverse", "--remove", "tcp:\(port)"])
    }

    private func runAdb(_ adbPath: String, arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    func runDevices(adbPath: String) -> [(serial: String, state: String, isUsb: Bool, model: String?)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = ["devices", "-l"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        var result: [(serial: String, state: String, isUsb: Bool, model: String?)] = []
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else { return [] }
            result = Self.parseDevicesListing(text)
        } catch {
            return []
        }
        return result
    }

    /// Parses `adb devices -l` output. Fields are space- or tab-separated:
    /// `serial state [product:... model:... device:... transport_id:N]`.
    static func parseDevicesListing(_ text: String) -> [(serial: String, state: String, isUsb: Bool, model: String?)] {
        var result: [(serial: String, state: String, isUsb: Bool, model: String?)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("List of devices"),
                  !trimmed.hasPrefix("*") else { continue }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let serial = String(parts[0])
            let state = String(parts[1])
            let details = parts.dropFirst(2).map(String.init)
            let model = details.first(where: { $0.hasPrefix("model:") })
                .map { String($0.dropFirst("model:".count)) }
            let isUsb = USBDeviceManager.isUSBTransport(serial: serial, detailTokens: details)
            result.append((serial, state, isUsb, model))
        }
        return result
    }
}
