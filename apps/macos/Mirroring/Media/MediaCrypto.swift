import CryptoKit
import Foundation

final class MediaCrypto {
    private let key: SymmetricKey
    private let salt: [UInt8]

    init(keyHex: String, saltHex: String) throws {
        guard keyHex.count == 64, saltHex.count == 8,
              let keyData = Self.hexToData(keyHex), keyData.count == 32,
              let saltData = Self.hexToData(saltHex), saltData.count == 4 else {
            throw MediaWireError.invalidKey
        }
        self.key = SymmetricKey(data: keyData)
        self.salt = Array(saltData)
    }

    func seal(header: MediaHeader, payload: [UInt8]) throws -> [UInt8] {
        guard payload.count == Int(header.payloadLength) else { throw MediaWireError.invalidLength }
        guard payload.count <= MediaWire.maxPayloadSize else { throw MediaWireError.payloadTooLarge }
        let headerBytes = header.encode()
        let nonce = try makeNonce(header: header)
        let sealed = try AES.GCM.seal(
            Data(payload),
            using: key,
            nonce: nonce,
            authenticating: Data(headerBytes)
        )
        return headerBytes + Array(sealed.ciphertext) + Array(sealed.tag)
    }

    func open(_ datagram: [UInt8]) throws -> (header: MediaHeader, payload: [UInt8]) {
        guard datagram.count >= MediaWire.headerSize + MediaWire.tagSize else {
            throw MediaWireError.truncatedHeader
        }
        let headerBytes = Array(datagram[0..<MediaWire.headerSize])
        let header = try MediaHeader.decode(headerBytes)
        guard header.payloadLength <= UInt16(MediaWire.maxPayloadSize) else {
            throw MediaWireError.payloadTooLarge
        }
        let expected = MediaWire.headerSize + Int(header.payloadLength) + MediaWire.tagSize
        guard datagram.count == expected else { throw MediaWireError.invalidLength }
        let ciphertextStart = MediaWire.headerSize
        let ciphertextEnd = ciphertextStart + Int(header.payloadLength)
        let ciphertext = Data(datagram[ciphertextStart..<ciphertextEnd])
        let tag = Data(datagram[ciphertextEnd..<datagram.count])
        let nonce = try makeNonce(header: header)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        do {
            let opened = try AES.GCM.open(box, using: key, authenticating: Data(headerBytes))
            return (header, Array(opened))
        } catch {
            throw MediaWireError.authenticationFailed
        }
    }

    private func makeNonce(header: MediaHeader) throws -> AES.GCM.Nonce {
        var nonce = [UInt8](repeating: 0, count: 12)
        nonce[0] = salt[0]
        nonce[1] = salt[1]
        nonce[2] = salt[2]
        nonce[3] = salt[3]
        MediaHeader.writeU32(&nonce, 4, header.ssrc)
        MediaHeader.writeU32(&nonce, 8, header.sequence)
        do {
            return try AES.GCM.Nonce(data: Data(nonce))
        } catch {
            throw MediaWireError.invalidKey
        }
    }

    static func hexToData(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}

final class ReplayWindow {
    private let windowSize: Int
    private var initialized = false
    private var highest: Int64 = 0
    private var seen: [Bool]

    init(windowSize: Int = 128) {
        self.windowSize = max(1, windowSize)
        self.seen = [Bool](repeating: false, count: max(1, windowSize))
    }

    func accept(_ sequence: UInt64) -> Bool {
        let value = Int64(bitPattern: sequence)
        if !initialized {
            initialized = true
            highest = value
            seen[0] = true
            return true
        }
        if value > highest {
            let shift = value - highest
            if shift >= Int64(windowSize) {
                seen = [Bool](repeating: false, count: windowSize)
            } else {
                let amount = Int(shift)
                if amount > 0 {
                    for i in stride(from: windowSize - 1, through: amount, by: -1) {
                        seen[i] = seen[i - amount]
                    }
                    for i in 0..<amount { seen[i] = false }
                }
            }
            seen[0] = true
            highest = value
            return true
        }
        let offset = highest - value
        if offset >= Int64(windowSize) { return false }
        let index = Int(offset)
        if seen[index] { return false }
        seen[index] = true
        return true
    }
}
