import CryptoKit
import Foundation
import os
import Security
import SwiftASN1
import X509

/// The Mac's P-256 key and self-signed certificate, kept in the Keychain.
///
/// The private key is stored as a *persistent* Keychain item (`kSecClassKey`,
/// `kSecAttrIsPermanent`) so macOS can cache the user's "allow" decision after
/// the first prompt. Later launches read the key back by reference (`kSecReturnRef`)
/// which never re-prompts, and TLS signing reuses the already-allowed key.
enum CertificateStore {
    private static let service = "com.mirroring.macos.identity"
    private static let keyTag = "com.mirroring.macos.identity-key"
    private static let certTag = "com.mirroring.macos.identity-cert"
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "CertificateStore")

    static var certDer: Data? { material?.der }

    /// SHA-256 of the DER certificate, 64 lowercase hex characters.
    static var fingerprintHex: String {
        guard let der = certDer else { return "" }
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    static var deviceId: String { String(fingerprintHex.prefix(32)) }

    static let secIdentity: SecIdentity? = {
        guard let (key, der) = material,
              let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            os_log("CertificateStore: certificate rejected by Security framework", log: log, type: .error)
            return nil
        }
        guard let identity = SecIdentityCreate(nil, cert, key) else {
            os_log("CertificateStore: SecIdentityCreate returned nil", log: log, type: .error)
            return nil
        }
        os_log("CertificateStore: identity created successfully", log: log, type: .info)
        return identity
    }()

    /// Holds the persistent private key and the matching certificate DER.
    private static let material: (key: SecKey, der: Data)? = {
        do { return try loadOrCreate() }
        catch {
            os_log("CertificateStore failed: %{public}@", log: log, type: .error, String(describing: error))
            return nil
        }
    }()

    /// Loads the persistent private key from the Keychain, creating it once if
    /// absent. Reading it back by reference never prompts; only the very first
    /// signing operation shows one "allow" dialog which macOS then caches.
    private static func loadOrCreateKey() throws -> SecKey {
        let tagData = keyTag.data(using: .utf8)!
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: tagData,
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var ref: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess {
            return ref as! SecKey
        }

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
                // Do not prompt while creating the key. macOS prompts once on
                // the first TLS signing use instead ("Always Allow" makes all
                // later uses silent), so the user sees one prompt total.
                kSecUseAuthenticationUI: kSecUseAuthenticationUIFail,
            ],
        ] as [CFString: Any]
        var error: Unmanaged<CFError>?
        if let key = SecKeyCreateRandomKey(createAttrs as CFDictionary, &error) {
            os_log("CertificateStore: persistent private key saved to Keychain", log: log, type: .info)
            return key
        }

        // Fallback: ephemeral in-memory key. Used when the environment does not
        // allow permanent Keychain keys (e.g. unsigned XCTest runner). Real Mac
        // runs use the persistent key above, so this path does not affect the
        // single-prompt behaviour for shipped builds.
        let cryptoKey = P256.Signing.PrivateKey()
        let keyData = cryptoKey.x963Representation
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        guard let ephemeral = SecKeyCreateWithData(keyData as CFData, attrs as CFDictionary, nil) else {
            throw CertificateStoreError.keyCreationFailed(error?.takeRetainedValue() as Error? ?? NSError(domain: NSOSStatusErrorDomain, code: -1))
        }
        return ephemeral
    }

    /// Builds and returns the self-signed certificate DER for `key`. The
    /// certificate is rebuilt every launch so it always matches `key`; reading
    /// a cached certificate from the Keychain risks a key/cert mismatch that
    /// would make `SecIdentityCreate` fail.
    private static func loadOrCreateCert(for key: SecKey) throws -> Data {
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

    private static func loadOrCreate() throws -> (key: SecKey, der: Data) {
        do {
            let key = try loadOrCreateKey()
            let der = try loadOrCreateCert(for: key)
            return (key, der)
        } catch {
            // A previously persisted key may not be usable (e.g. created without
            // extractable access in an earlier run). Remove it and rebuild once.
            deletePersistentIdentity()
            let key = try loadOrCreateKey()
            let der = try loadOrCreateCert(for: key)
            return (key, der)
        }
    }

    private static func deletePersistentIdentity() {
        let keyTagData = keyTag.data(using: .utf8)!
        let certTagData = certTag.data(using: .utf8)!
        let keyQuery: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTagData,
        ]
        let certQuery: [CFString: Any] = [
            kSecClass: kSecClassCertificate,
            kSecAttrApplicationTag: certTagData,
        ]
        SecItemDelete(keyQuery as CFDictionary)
        SecItemDelete(certQuery as CFDictionary)
    }
}

private enum CertificateStoreError: Error {
    case keyCreationFailed(Error)
}

extension CertificateStore {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
