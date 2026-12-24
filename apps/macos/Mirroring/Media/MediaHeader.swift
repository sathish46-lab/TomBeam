import Foundation

enum MediaWire {
    static let version: UInt8 = 1
    static let headerSize = 28
    static let tagSize = 16
    static let maxDatagramSize = 1200
    static let maxPayloadSize = maxDatagramSize - headerSize - tagSize

    static let flagKeyframe: UInt8 = 0x01
    static let flagEndOfFrame: UInt8 = 0x02
    static let flagConfig: UInt8 = 0x04

    static let codecNone: UInt8 = 0
    static let codecH264: UInt8 = 1
    static let codecHEVC: UInt8 = 2
    static let codecAACLC: UInt8 = 3

    static let typeVideo: UInt8 = 1
    static let typeAudio: UInt8 = 2
    static let typePing: UInt8 = 3
    static let typePong: UInt8 = 4
    static let typeKeyframeRequest: UInt8 = 5

    static func isKnownType(_ type: UInt8) -> Bool {
        type >= typeVideo && type <= typeKeyframeRequest
    }
}

enum MediaWireError: Error {
    case truncatedHeader, unsupportedVersion, unknownPacketType
    case invalidLength, payloadTooLarge, authenticationFailed, invalidKey
    case invalidFragment, malformedFrame
}

struct MediaHeader: Equatable {
    var version: UInt8 = MediaWire.version
    var type: UInt8
    var flags: UInt8
    var codec: UInt8
    var sequence: UInt32
    var timestamp: UInt32
    var ssrc: UInt32
    var frameSequence: UInt32
    var fragmentIndex: UInt16
    var fragmentCount: UInt16
    var payloadLength: UInt16

    func encode() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: MediaWire.headerSize)
        bytes[0] = version
        bytes[1] = type
        bytes[2] = flags
        bytes[3] = codec
        Self.writeU32(&bytes, 4, sequence)
        Self.writeU32(&bytes, 8, timestamp)
        Self.writeU32(&bytes, 12, ssrc)
        Self.writeU32(&bytes, 16, frameSequence)
        Self.writeU16(&bytes, 20, fragmentIndex)
        Self.writeU16(&bytes, 22, fragmentCount)
        Self.writeU16(&bytes, 24, payloadLength)
        Self.writeU16(&bytes, 26, 0)
        return bytes
    }

    static func decode(_ bytes: [UInt8]) throws -> MediaHeader {
        guard bytes.count >= MediaWire.headerSize else { throw MediaWireError.truncatedHeader }
        guard bytes[0] == MediaWire.version else { throw MediaWireError.unsupportedVersion }
        let type = bytes[1]
        guard MediaWire.isKnownType(type) else { throw MediaWireError.unknownPacketType }
        return MediaHeader(
            version: bytes[0],
            type: type,
            flags: bytes[2],
            codec: bytes[3],
            sequence: readU32(bytes, 4),
            timestamp: readU32(bytes, 8),
            ssrc: readU32(bytes, 12),
            frameSequence: readU32(bytes, 16),
            fragmentIndex: readU16(bytes, 20),
            fragmentCount: readU16(bytes, 22),
            payloadLength: readU16(bytes, 24)
        )
    }

    static func writeU16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    static func writeU32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }

    static func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) |
            (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }
}
