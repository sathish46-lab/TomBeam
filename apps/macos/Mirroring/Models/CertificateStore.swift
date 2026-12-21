import CryptoKit
import Foundation
import Security
import SwiftASN1
import X509

/// The Mac's P-256 key and self-signed certificate, kept in the Keychain.
enum CertificateStore {
    private static let service = "com.mirroring.macos.identity"
    private static let keyTag = "com.mirroring.macos.identity.key"

    private static let material: (key: P256.Signing.PrivateKey, der: Data)? = {
        do { return try loadOrCreate() }
        catch {
            print("CertificateStore failed: \(error)")
            return nil
        }
    }()

    static var certDer: Data? { material?.der }

    /// SHA-256 of the DER certificate, 64 lowercase hex characters.
    static var fingerprintHex: String {
        guard let der = certDer else { return "" }
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    static var deviceId: String { String(fingerprintHex.prefix(32)) }

    static let secIdentity: SecIdentity? = {
        guard let material,
              let cert = SecCertificateCreateWithData(nil, material.der as CFData) else {
            print("CertificateStore: certificate rejected by Security framework")
            return nil
        }
        guard let key = loadPrivateKeyRef() else {
            print("CertificateStore: could not load private key from Keychain")
            return nil
        }
        guard let identity = SecIdentityCreate(nil, cert, key) else {
            print("CertificateStore: could not build identity")
            return nil
        }
        return identity
    }()

    private static func loadOrCreate() throws -> (key: P256.Signing.PrivateKey, der: Data) {
        if let keyData = read("key"), let der = read("cert") {
            return (try P256.Signing.PrivateKey(x963Representation: keyData), der)
        }
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName { CommonName("Mirroring Mac") }
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(key.publicKey),
            notValidBefore: Date().addingTimeInterval(-86_400),
            notValidAfter: Date().addingTimeInterval(3650 * 86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
            },
            issuerPrivateKey: .init(key))
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        let der = Data(serializer.serializedBytes)
        try save("key", key.x963Representation)
        try savePrivateKeyToKeychain(key.x963Representation)
        try save("cert", der)
        return (key, der)
    }

    private static func loadPrivateKeyRef() -> SecKey? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTag,
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecReturnRef: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let item else { return nil }
        return unsafeBitCast(item, to: SecKey.self)
    }

    private static func savePrivateKeyToKeychain(_ data: Data) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTag,
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service,
         kSecAttrAccount: account]
    }

    private static func read(_ account: String) -> Data? {
        var search = query(account)
        search[kSecReturnData] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func save(_ account: String, _ data: Data) throws {
        SecItemDelete(query(account) as CFDictionary)
        var item = query(account)
        item[kSecValueData] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

extension CertificateStore {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
