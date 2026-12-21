import CryptoKit
import Foundation
import os
import Security
import SwiftASN1
import X509

/// The Mac's P-256 key and self-signed certificate, kept in the Keychain.
enum CertificateStore {
    private static let service = "com.mirroring.macos.identity"
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "CertificateStore")

    private static let material: (key: P256.Signing.PrivateKey, der: Data)? = {
        do { return try loadOrCreate() }
        catch {
            os_log("CertificateStore failed: %{public}@", log: log, type: .error, String(describing: error))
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
            os_log("CertificateStore: certificate rejected by Security framework", log: log, type: .error)
            return nil
        }
        let keyData = material.key.x963Representation
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        guard let key = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, nil) else {
            os_log("CertificateStore: SecKeyCreateWithData returned nil", log: log, type: .error)
            return nil
        }
        guard let identity = SecIdentityCreate(nil, cert, key) else {
            os_log("CertificateStore: SecIdentityCreate returned nil", log: log, type: .error)
            return nil
        }
        os_log("CertificateStore: identity created successfully", log: log, type: .info)
        return identity
    }()

    /// Encodes a raw P-256 private key scalar as SEC 1 ECPrivateKey DER for SecKeyCreateWithData.
    private static func sec1DerPrivateKey(_ rawKey: Data) -> Data {
        var der = Data()
        der.append(0x30) // SEQUENCE
        der.append(0x31) // total content length 49
        der.append(0x02) // INTEGER
        der.append(0x01) // length 1
        der.append(0x01) // version
        der.append(0x04) // OCTET STRING
        der.append(0x20) // length 32
        der.append(rawKey)
        der.append(0xA0) // [0] context-specific
        der.append(0x0A) // length 10
        der.append(0x30) // SEQUENCE (ECParameters)
        der.append(0x08) // length 8
        der.append(0x06) // OID
        der.append(0x05) // length 5
        der.append(0x2B) // 1.2
        der.append(0x81) // 840
        der.append(0x04) // 10045
        der.append(0x00) // 3
        der.append(0x0A) // 7 (prime256v1)
        return der
    }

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
        try save("cert", der)
        os_log("CertificateStore: key and cert saved to Keychain", log: log, type: .info)
        return (key, der)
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
            os_log("CertificateStore: SecItemAdd failed with status %{public}d", log: log, type: .error, Int(status))
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

extension CertificateStore {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
