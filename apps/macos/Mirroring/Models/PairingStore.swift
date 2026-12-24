import Foundation
import os
import Security

/// Persistence boundary for paired devices so unit tests can run without
/// touching the user's real Keychain.
protocol PairingDevicePersistence {
    func load() -> [PairingStore.PairedDevice]
    func save(_ devices: [PairingStore.PairedDevice])
}

struct KeychainPairingPersistence: PairingDevicePersistence {
    private static let pairedService = "com.mirroring.macos.paired-devices"
    private static let pairedAccount = "paired"

    func load() -> [PairingStore.PairedDevice] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.pairedService,
            kSecAttrAccount: Self.pairedAccount,
            kSecReturnData: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let array = try? JSONDecoder().decode([PairingStore.PairedDevice].self, from: data) else {
            return []
        }
        return array
    }

    func save(_ devices: [PairingStore.PairedDevice]) {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.pairedService,
            kSecAttrAccount: Self.pairedAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = data
        _ = SecItemAdd(item as CFDictionary, nil)
    }
}

final class InMemoryPairingPersistence: PairingDevicePersistence {
    private var devices: [PairingStore.PairedDevice]

    init(devices: [PairingStore.PairedDevice] = []) {
        self.devices = devices
    }

    func load() -> [PairingStore.PairedDevice] { devices }
    func save(_ devices: [PairingStore.PairedDevice]) { self.devices = devices }
}

/// Pairing token and paired-device store used by the Mac.
/// Token validity and expiry are decided only by the Mac's clock.
/// Paired devices are persisted in the Keychain so they survive app restart.
class PairingStore {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "PairingStore")

    struct TokenEntry {
        var expiresAt: Date
        var used: Bool = false
    }

    struct PairedDevice: Codable, Equatable {
        let deviceId: String
        let name: String
        let platform: String
        let fingerprint: String
    }

    enum ConsumeOutcome {
        case accepted(TokenEntry)
        case rejected(reason: ConsumeReason, nowLocked: Bool)
    }

    enum ConsumeReason {
        case unknown, expired, reused, locked
    }

    private var tokens = [String: TokenEntry]()
    private var pairedDevices = [String: PairedDevice]()
    private var _failureCount = 0
    private let lock = NSLock()
    private let persistence: PairingDevicePersistence

    init(persistence: PairingDevicePersistence = KeychainPairingPersistence()) {
        self.persistence = persistence
        loadPairedDevices()
    }

    func generateToken() -> String {
        let token = SecureToken.next()
        let expiresAt = Date().addingTimeInterval(60)
        lock.lock()
        // Only the most recently shown code is valid.
        tokens.removeAll()
        tokens[token] = TokenEntry(expiresAt: expiresAt)
        _failureCount = 0
        lock.unlock()
        return token
    }

    func consumeToken(_ token: String) -> ConsumeOutcome {
        lock.lock()
        defer { lock.unlock() }
        if _failureCount >= 5 {
            return .rejected(reason: .locked, nowLocked: true)
        }
        guard var entry = tokens[token] else {
            return reject(.unknown)
        }
        if entry.used {
            return reject(.reused)
        }
        if Date() > entry.expiresAt {
            return reject(.expired)
        }
        entry.used = true
        tokens[token] = entry
        return .accepted(entry)
    }

    func isLocked() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _failureCount >= 5
    }

    /// Consume a 9-digit check code typed on the phone (manual entry). The code
    /// is matched against the active token(s) using the Mac's certificate
    /// fingerprint, so it proves the phone saw the current code on screen.
    func consumeCheckCode(_ code: String, fingerprint: String) -> ConsumeOutcome {
        lock.lock()
        defer { lock.unlock() }
        if _failureCount >= 5 {
            return .rejected(reason: .locked, nowLocked: true)
        }
        let digits = code.filter { $0.isNumber }
        guard digits.count == 9 else {
            return reject(.unknown)
        }
        var matchedToken: String?
        for token in tokens.keys {
            let expected = CheckCode.make(token: token, fingerprint: fingerprint).filter { $0.isNumber }
            if Self.constantTimeEqual(expected, digits) {
                matchedToken = token
                break
            }
        }
        guard let matchedToken, var entry = tokens[matchedToken] else {
            return reject(.unknown)
        }
        if entry.used {
            return reject(.reused)
        }
        if Date() > entry.expiresAt {
            return reject(.expired)
        }
        entry.used = true
        tokens[matchedToken] = entry
        return .accepted(entry)
    }

    var failureCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _failureCount
    }

    func resetFailures() {
        lock.lock(); defer { lock.unlock() }
        _failureCount = 0
    }

    private func reject(_ reason: ConsumeReason) -> ConsumeOutcome {
        _failureCount += 1
        return .rejected(reason: reason, nowLocked: _failureCount >= 5)
    }

    func addPairedDevice(deviceId: String, name: String, platform: String, fingerprint: String) {
        lock.lock()
        pairedDevices[deviceId] = PairedDevice(deviceId: deviceId, name: name,
                                               platform: platform,
                                               fingerprint: fingerprint.lowercased())
        persistPairedDevicesLocked()
        lock.unlock()
    }

    func isPaired(deviceId: String, fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return pairedDevices[deviceId]?.fingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame
    }

    func removePairedDevice(deviceId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let removed = pairedDevices.removeValue(forKey: deviceId) != nil
        if removed { persistPairedDevicesLocked() }
        return removed
    }

    var pairedDevicesSnapshot: [String: PairedDevice] {
        lock.lock(); defer { lock.unlock() }
        return pairedDevices
    }

    func clearTokens() {
        lock.lock(); defer { lock.unlock() }
        tokens.removeAll()
    }

    // MARK: - Persistence and comparison helpers

    private func persistPairedDevicesLocked() {
        persistence.save(Array(pairedDevices.values))
    }

    private func loadPairedDevices() {
        for device in persistence.load() {
            pairedDevices[device.deviceId] = device
        }
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }
}

private enum SecureToken {
    private static let random = SystemRandomNumberGenerator()

    static func next() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { return "" }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
