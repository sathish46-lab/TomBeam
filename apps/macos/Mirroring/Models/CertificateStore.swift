import CryptoKit
import Foundation
import os
import Security
import SwiftASN1
import X509

/// The Mac's P-256 key and self-signed certificate, kept in the Keychain.
///
/// The private key is stored as a persistent Keychain item
/// (`kSecClassKey`, `kSecAttrIsPermanent`) so macOS can cache the user's
/// "allow" decision after the first prompt. The certificate DER is stored
/// as a separate `kSecClassGenericPassword` item so the fingerprint stays
/// stable across launches and updates.
///
/// Both are loaded together. If either is missing
/// (`errSecItemNotFound`) a new identity is created. If either load fails
/// for any other reason (locked, access denied) the error is surfaced and
/// no new identity is generated. A key that does not match the stored
/// certificate is also replaced with a fresh identity.
enum CertificateStore {
    struct Names {
        let service: String
        let keyTag: String
        let certAccount: String

        static let production = Names(
            service: "com.mirroring.macos.identity",
            keyTag: "com.mirroring.macos.identity-key",
            certAccount: "identity-cert"
        )

        static let dev = Names(
            service: "com.mirroring.macos.dev.identity",
            keyTag: "com.mirroring.macos.dev.identity-key",
            certAccount: "identity-cert-dev"
        )
    }

    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "CertificateStore")

    /// Last load error, if any. Surfaced to the UI so the user knows why
    /// TLS is unavailable.
    static var loadError: String? { _loadError }
    private static var _loadError: String? = nil

    static var certDer: Data? { material?.der }

    /// SHA-256 of the DER certificate, 64 lowercase hex characters.
    static var fingerprintHex: String {
        guard let der = certDer else { return "" }
        return sha256Hex(der)
    }

    static var deviceId: String { String(fingerprintHex.prefix(32)) }

    /// Holds the persistent private key and the matching certificate DER.
    private static let material: (key: SecKey, der: Data)? = {
        do {
            if TestEnvironment.isRunningTests {
                return try createEphemeralIdentity()
            }
            return try loadOrCreateIdentity(names: AppVariant.keychainNames)
        } catch {
            _loadError = String(describing: error)
            os_log("CertificateStore: identity unavailable: %{public}@",
                   log: log, type: .error, String(describing: error))
            return nil
        }
    }()

    static let secIdentity: SecIdentity? = {
        guard let (key, der) = material else { return nil }
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            _loadError = "CertificateStore: certificate rejected by Security framework"
            os_log("CertificateStore: certificate rejected by Security framework", log: log, type: .error)
            return nil
        }
        guard let identity = SecIdentityCreate(nil, cert, key) else {
            _loadError = "CertificateStore: SecIdentityCreate returned nil"
            os_log("CertificateStore: SecIdentityCreate returned nil", log: log, type: .error)
            return nil
        }
        os_log("CertificateStore: identity loaded", log: log, type: .info)
        return identity
    }()

    // MARK: - Identity load / create

    static func loadOrCreateIdentity(names: Names) throws -> (key: SecKey, der: Data) {
        if isProtectedInTests(names) {
            return try createEphemeralIdentity()
        }
        return try resolveIdentity(
            loadKey: { try loadKey(tag: names.keyTag) },
            loadCert: { try loadCert(service: names.service, account: names.certAccount) },
            create: { try createFreshIdentity(names: names) }
        )
    }

    /// Pure decision step: create only when an item is missing or the loaded
    /// key/certificate pair does not match. Every other error is rethrown.
    static func resolveIdentity(
        loadKey: () throws -> SecKey,
        loadCert: () throws -> Data,
        create: () throws -> (key: SecKey, der: Data)
    ) throws -> (key: SecKey, der: Data) {
        do {
            let key = try loadKey()
            let der = try loadCert()
            guard publicKeyMatches(key: key, certDer: der) else {
                return try create()
            }
            return (key, der)
        } catch CertificateStoreError.itemNotFound {
            return try create()
        }
    }

    /// Loads the persistent private key from the Keychain.
    /// Throws `itemNotFound` if no key exists, or `keychainError` on any
    /// other Keychain failure (locked, access denied, etc.).
    private static func loadKey(tag: String) throws -> SecKey {
        let tagData = tag.data(using: .utf8)!
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: tagData,
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var ref: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &ref)
        if status == errSecSuccess {
            guard let ref else {
                throw CertificateStoreError.keychainError(errSecDecode)
            }
            return ref as! SecKey
        }
        if isNotFound(status) {
            throw CertificateStoreError.itemNotFound
        }
        throw CertificateStoreError.keychainError(status)
    }

    private static func createEphemeralIdentity() throws -> (key: SecKey, der: Data) {
        let createAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: false,
                kSecAttrIsExtractable: true,
            ],
        ] as [CFString: Any]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(createAttrs as CFDictionary, &error) else {
            let cfError = error?.takeRetainedValue()
            throw CertificateStoreError.keyCreationFailed(
                cfError as Error? ?? NSError(domain: NSOSStatusErrorDomain, code: -1)
            )
        }
        return (key, try createCert(for: key))
    }

    /// Creates a new persistent private key in the Keychain.
    private static func createKey(names: Names) throws -> SecKey {
        let tagData = names.keyTag.data(using: .utf8)!
        let createAttrs: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: tagData,
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: true,
                kSecAttrIsExtractable: true,
                kSecAttrApplicationTag: tagData,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
                kSecUseAuthenticationUI: kSecUseAuthenticationUIFail,
            ],
        ] as [CFString: Any]
        var error: Unmanaged<CFError>?
        if let key = SecKeyCreateRandomKey(createAttrs as CFDictionary, &error) {
            os_log("CertificateStore: persistent private key saved to Keychain", log: log, type: .info)
            return key
        }
        let cfError = error?.takeRetainedValue()
        throw CertificateStoreError.keyCreationFailed(cfError as Error? ?? NSError(domain: NSOSStatusErrorDomain, code: -1))
    }

    /// Loads the certificate DER from the Keychain.
    private static func loadCert(service: String, account: String) throws -> Data {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess {
            guard let data = item as? Data, !data.isEmpty else {
                throw CertificateStoreError.itemNotFound
            }
            return data
        }
        if isNotFound(status) {
            throw CertificateStoreError.itemNotFound
        }
        throw CertificateStoreError.keychainError(status)
    }

    /// Saves the certificate DER to the Keychain.
    private static func saveCert(service: String, account: String, der: Data) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData] = der as CFData
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            throw CertificateStoreError.keychainError(status)
        }
        os_log("CertificateStore: certificate DER saved to Keychain", log: log, type: .info)
    }

    /// Creates a self-signed certificate DER for the given key.
    private static func createCert(for key: SecKey) throws -> Data {
        let privateKey = try Certificate.PrivateKey(key)
        let name = try DistinguishedName { CommonName("Mirroring Mac") }
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: privateKey.publicKey,
            notValidBefore: Date().addingTimeInterval(-86_400),
            notValidAfter: Date().addingTimeInterval(3650 * 86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
            },
            issuerPrivateKey: privateKey
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return Data(serializer.serializedBytes)
    }

    /// Returns true if the certificate's public key matches the private key.
    private static func publicKeyMatches(key: SecKey, certDer: Data) -> Bool {
        guard let cert = SecCertificateCreateWithData(nil, certDer as CFData) else {
            return false
        }
        guard let certPublicKey = SecCertificateCopyKey(cert) else {
            return false
        }
        var error: Unmanaged<CFError>?
        guard let keyPublicKey = SecKeyCopyPublicKey(key),
              let keyData = SecKeyCopyExternalRepresentation(keyPublicKey, &error) as Data?,
              let certKeyData = SecKeyCopyExternalRepresentation(certPublicKey, &error) as Data? else {
            return false
        }
        return keyData == certKeyData
    }

    /// Creates a brand-new identity (key + certificate) and stores both.
    private static func createFreshIdentity(names: Names) throws -> (key: SecKey, der: Data) {
        deletePersistentIdentity(names: names)
        let key = try createKey(names: names)
        let der = try createCert(for: key)
        try saveCert(service: names.service, account: names.certAccount, der: der)
        return (key, der)
    }

    /// Removes both the private key and certificate from the Keychain.
    /// The app must be restarted to generate a new identity.
    static func resetIdentity() {
        guard !TestEnvironment.isRunningTests else { return }
        deletePersistentIdentity(names: AppVariant.keychainNames)
        _loadError = nil
        os_log("CertificateStore: identity reset — restart the app to generate a new one", log: log, type: .info)
    }

    static func deleteIdentity(names: Names) {
        guard !isProtectedInTests(names) else { return }
        deletePersistentIdentity(names: names)
    }

    private static func isProtectedInTests(_ names: Names) -> Bool {
        guard TestEnvironment.isRunningTests else { return false }
        return [Names.production, Names.dev].contains { protected in
            names.service == protected.service
                && names.keyTag == protected.keyTag
                && names.certAccount == protected.certAccount
        }
    }

    /// Removes both the private key and certificate from the Keychain.
    private static func deletePersistentIdentity(names: Names) {
        let keyTagData = names.keyTag.data(using: .utf8)!
        let keyQuery: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTagData,
        ]
        let certQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: names.service,
            kSecAttrAccount: names.certAccount,
        ]
        SecItemDelete(keyQuery as CFDictionary)
        SecItemDelete(certQuery as CFDictionary)
    }

    private static func isNotFound(_ status: OSStatus) -> Bool {
        status == errSecItemNotFound
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum CertificateStoreError: Error {
    case itemNotFound
    case keychainError(OSStatus)
    case keyCreationFailed(Error)
}
