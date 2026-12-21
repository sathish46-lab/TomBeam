import Foundation
import Security
import CryptoKit

/// Creates and stores the Mac's device key pair and self-signed X.509
/// certificate in the Keychain. Fingerprint is SHA-256 of the DER-encoded
/// certificate, the same value carried in the pairing QR.
enum CertificateStore {
    private static let keyTag = "com.mirroring.macos.device-key"
    private static let certTag = "com.mirroring.macos.device-cert"
    private static let cn = "Mirroring Device"
    private static let validityDays: TimeInterval = 365 * 24 * 60 * 60

    /// Stable per-install device id derived from the certificate DER.
    static var deviceId: String {
        guard let der = certDer else { return "" }
        return sha256Hex(der).prefix(32).map { String($0) }.joined()
    }

    /// SHA-256 of the DER-encoded certificate (lowercase hex, 64 chars).
    static var fingerprintHex: String {
        guard let der = certDer else { return "" }
        return sha256Hex(der)
    }

    /// Raw DER bytes of the self-signed certificate.
    static var certDer: Data? {
        if let existing = loadCertDer() { return existing }
        return createAndStoreCert()
    }

    static var secIdentity: SecIdentity? {
        guard let certDer = certDer,
              let cert = SecCertificateCreateWithData(nil, certDer as CFData),
              let key = loadPrivateKey() else { return nil }
        let identity = SecIdentityCreate(nil, cert, key)
        return identity
    }

    // MARK: - Keychain persistence

    private static func loadCertDer() -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrApplicationTag: certTag,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return (item as? Data)
    }

    private static func loadPrivateKey() -> SecKey? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTag,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return (item as! SecKey)
    }

    private static func createAndStoreCert() -> Data? {
        guard let keyPair = createOrLoadKeyPair() else { return nil }
        let now = Date()
        let notAfter = now.addingTimeInterval(validityDays)
        guard let der = buildSelfSignedCertDer(publicKey: keyPair.public,
                                               privateKey: keyPair.private,
                                               serial: randomSerial(),
                                               notBefore: now,
                                               notAfter: notAfter) else { return nil }
        _ = storeCertDer(der)
        return der
    }

    private static func storeCertDer(_ der: Data) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrApplicationTag: certTag,
        ]
        SecItemDelete(query as CFDictionary)
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrApplicationTag: certTag,
            kSecValueData: der,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    // MARK: - Key pair

    private static func createOrLoadKeyPair() -> (public: SecKey, private: SecKey)? {
        if let existing = loadExistingKeyPair() { return existing }
        return createKeyPair()
    }

    private static func loadExistingKeyPair() -> (public: SecKey, private: SecKey)? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTag,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var privateRef: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &privateRef) == errSecSuccess else { return nil }
        let pubQuery: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrApplicationTag: keyTag + "-pub",
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var pubRef: CFTypeRef?
        guard SecItemCopyMatching(pubQuery as CFDictionary, &pubRef) == errSecSuccess else { return nil }
        return (pubRef as! SecKey, privateRef as! SecKey)
    }

    private static func createKeyPair() -> (public: SecKey, private: SecKey)? {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: true,
                kSecAttrApplicationTag: keyTag,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ],
            kSecPublicKeyAttrs: [
                kSecAttrIsPermanent: true,
                kSecAttrApplicationTag: keyTag + "-pub",
            ],
        ]
        var pub: SecKey?, priv: SecKey?
        let status = SecKeyGeneratePair(attributes as CFDictionary, &pub, &priv)
        guard status == errSecSuccess, let pub = pub, let priv = priv else { return nil }
        return (pub, priv)
    }

    // MARK: - Minimal self-signed X.509 v1 DER builder

    private static func buildSelfSignedCertDer(publicKey: SecKey,
                                               privateKey: SecKey,
                                               serial: Data,
                                               notBefore: Date,
                                               notAfter: Date) -> Data? {
        guard let pubDer = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { return nil }
        let tbs = buildTbsCertificate(publicKeyDer: pubDer, serial: serial,
                                      notBefore: notBefore, notAfter: notAfter)
        guard let signature = signTbs(tbs, with: privateKey) else { return nil }
        let seq = derSequence(tbs + derSequence(derOid("1.2.840.10045.4.3.2") + derNull()) + derBitString(signature, 0))
        return seq
    }

    private static func buildTbsCertificate(publicKeyDer: Data, serial: Data,
                                            notBefore: Date, notAfter: Date) -> Data {
        return derSequence(
            derExplicit0(derInteger(Data([0]))) + // version v1
            derInteger(serial) +
            derSequence(derOid("1.2.840.10045.4.3.2") + derNull()) + // signature alg
            buildDistinguishedName() + // issuer
            derSequence(derUtcTime(notBefore) + derUtcTime(notAfter)) + // validity
            buildDistinguishedName() + // subject
            derSequence(derOctetString(pubKeyOidAndKey(publicKeyDer))) // subjectPublicKeyInfo
        )
    }

    private static func buildDistinguishedName() -> Data {
        let cn = cn.data(using: .utf8) ?? Data()
        let cnAttr = derSequence(derOid("2.5.4.3") + derPrintableString(cn))
        return derSequence(derSetOf(cnAttr))
    }

    private static func pubKeyOidAndKey(_ publicKeyDer: Data) -> Data {
        // SubjectPublicKeyInfo ::= SEQUENCE { algorithm AlgorithmIdentifier, subjectPublicKey BIT STRING }
        let algId = derSequence(derOid("1.2.840.10045.2.1") + derNull()) // id-ecPublicKey
        // EC public key: uncompressed point (0x04 || x || y)
        return derSequence(algId + derBitString(publicKeyDer, 0))
    }

    private static func signTbs(_ tbs: Data, with privateKey: SecKey) -> Data? {
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(privateKey, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &error) as Data? else { return nil }
        return toEcdsaSigValueDer(raw: sig)
    }

    private static func toEcdsaSigValueDer(raw: Data) -> Data? {
        let half = raw.count / 2
        let r = derInteger(raw.subdata(in: 0..<half))
        let s = derInteger(raw.subdata(in: half..<raw.count))
        return derSequence(r + s)
    }

    // MARK: - DER primitives

    private static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func randomSerial() -> Data {
        var bytes = [UInt8](repeating: 0, count: 20)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        // Ensure positive (top bit clear)
        bytes[0] &= 0x7F
        return Data(bytes)
    }

    private static func derSequence(_ content: Data) -> Data { derPrimitive(0x30, content) }
    private static func derSetOf(_ content: Data) -> Data { derPrimitive(0x31, content) }
    private static func derOctetString(_ content: Data) -> Data { derPrimitive(0x04, content) }
    private static func derBitString(_ payload: Data, _ unusedBits: Int) -> Data {
        return derPrimitive(0x03, Data([UInt8(unusedBits)]) + payload)
    }
    private static func derInteger(_ value: Data) -> Data {
        var bytes = value
        // Strip leading zeros, ensure top bit clear for positive
        while bytes.count > 1, bytes[0] == 0x00 { bytes.removeFirst() }
        if bytes.count > 0, bytes[0] & 0x80 != 0 { bytes.insert(0x00, at: 0) }
        return derPrimitive(0x02, bytes)
    }
    private static func derPrintableString(_ bytes: Data) -> Data { derPrimitive(0x13, bytes) }
    private static func derNull() -> Data { Data([0x05, 0x00]) }
    private static func derOid(_ oid: String) -> Data { derPrimitive(0x06, encodeOid(oid)) }
    private static func derExplicit0(_ content: Data) -> Data { derTagged(0xA0, content) }
    private static func derTagged(_ tag: Int, _ content: Data) -> Data { derPrimitive(UInt8(tag), content) }

    private static func derPrimitive(_ tag: UInt8, _ content: Data) -> Data {
        return Data([tag]) + encodeLength(content.count) + content
    }

    private static func encodeOid(_ oid: String) -> Data {
        let parts = oid.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return Data() }
        var out = Data([UInt8(40 * parts[0] + parts[1])])
        for part in parts.dropFirst(2) {
            out.append(contentsOf: encodeBase128(part))
        }
        return out
    }

    private static func encodeBase128(_ value: Int) -> [UInt8] {
        var stack: [UInt8] = []
        var remaining = value
        repeat {
            stack.append(UInt8(remaining & 0x7F))
            remaining >>= 7
        } while remaining > 0
        var encoded: [UInt8] = []
        for (idx, byte) in stack.reversed().enumerated() {
            encoded.append(idx < stack.count - 1 ? byte | 0x80 : byte)
        }
        return encoded
    }

    private static func encodeLength(_ n: Int) -> Data {
        if n < 128 { return Data([UInt8(n)]) }
        var numBytes = 1
        var temp = n
        while temp > 0xFF { temp >>= 8; numBytes += 1 }
        var bytes = [UInt8](repeating: 0, count: 1 + numBytes)
        bytes[0] = UInt8(0x80 | numBytes)
        for idx in (1...numBytes).reversed() {
            bytes[idx] = UInt8((n >> ((idx - 1) * 8)) & 0xFF)
        }
        return Data(bytes)
    }

    private static func derUtcTime(_ date: Date) -> Data {
        let df = DateFormatter()
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyMMddHHmmss'Z'"
        let s = df.string(from: date)
        return derTagged(0x17, Data(s.utf8))
    }
}
