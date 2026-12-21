import Foundation
import Security

/// Pairing token and paired-device store used by the Mac.
/// Token validity and expiry are decided only by the Mac's clock.
/// Paired devices are persisted in the Keychain so they survive app restart.
class PairingStore {
    private static let pairedService = "com.mirroring.macos.paired-devices"
    private static let pairedAccount = "paired"

    struct TokenEntry {
        var expiresAt: Date
        var used: Bool = false
    }

    struct PairedDevice: Codable {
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

    init() {
        loadPairedDevicesFromKeychain()
    }

    func generateToken() -> String {
        let token = SecureToken.next()
        let expiresAt = Date().addingTimeInterval(60)
        lock.lock()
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
        lock.lock(); defer { lock.unlock() }
        pairedDevices[deviceId] = PairedDevice(deviceId: deviceId, name: name, platform: platform, fingerprint: fingerprint)
        savePairedDevicesToKeychain()
    }

    func isPaired(deviceId: String, fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return pairedDevices[deviceId]?.fingerprint == fingerprint
    }

    func removePairedDevice(deviceId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let removed = pairedDevices.removeValue(forKey: deviceId) != nil
        if removed { savePairedDevicesToKeychain() }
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

    // MARK: - Keychain persistence for paired devices

    private func savePairedDevicesToKeychain() {
        let array = Array(pairedDevices.values)
        guard let data = try? JSONEncoder().encode(array) else { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: PairingStore.pairedService,
            kSecAttrAccount: PairingStore.pairedAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = data
        _ = SecItemAdd(item as CFDictionary, nil)
    }

    private func loadPairedDevicesFromKeychain() {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: PairingStore.pairedService,
            kSecAttrAccount: PairingStore.pairedAccount,
            kSecReturnData: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let array = try? JSONDecoder().decode([PairedDevice].self, from: data) else { return }
        for device in array {
            pairedDevices[device.deviceId] = device
        }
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
