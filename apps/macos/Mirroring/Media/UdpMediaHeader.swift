import Foundation

/// UDP media packet header (26 bytes).
///
/// Layout (all multibyte big-endian):
///   version u8, flags u8 (key=0x01, last=0x02), frame_id u32,
///   packet_index u16, packet_count u16, capture_time_us u64, counter u64
///
/// The header is transmitted in the clear and used as AAD for the
/// AES-128-GCM seal that follows it. The counter field doubles as the
/// GCM nonce suffix (4-byte direction salt + 8-byte counter).
struct UdpMediaHeader: Equatable {
    let version: UInt8 = 1
    let flags: UInt8
    let frameId: UInt32
    let packetIndex: UInt16
    let packetCount: UInt16
    let captureTimeUs: UInt64
    let counter: UInt64

    static let headerSize = 26
    static let flagKey: UInt8 = 0x01
    static let flagLast: UInt8 = 0x02

    func encode() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Self.headerSize)
        bytes[0] = version
        bytes[1] = flags
        bytes[2] = UInt8((frameId >> 24) & 0xFF)
        bytes[3] = UInt8((frameId >> 16) & 0xFF)
        bytes[4] = UInt8((frameId >> 8) & 0xFF)
        bytes[5] = UInt8(frameId & 0xFF)
        bytes[6] = UInt8((packetIndex >> 8) & 0xFF)
        bytes[7] = UInt8(packetIndex & 0xFF)
        bytes[8] = UInt8((packetCount >> 8) & 0xFF)
        bytes[9] = UInt8(packetCount & 0xFF)
        bytes[10] = UInt8((captureTimeUs >> 56) & 0xFF)
        bytes[11] = UInt8((captureTimeUs >> 48) & 0xFF)
        bytes[12] = UInt8((captureTimeUs >> 40) & 0xFF)
        bytes[13] = UInt8((captureTimeUs >> 32) & 0xFF)
        bytes[14] = UInt8((captureTimeUs >> 24) & 0xFF)
        bytes[15] = UInt8((captureTimeUs >> 16) & 0xFF)
        bytes[16] = UInt8((captureTimeUs >> 8) & 0xFF)
        bytes[17] = UInt8(captureTimeUs & 0xFF)
        bytes[18] = UInt8((counter >> 56) & 0xFF)
        bytes[19] = UInt8((counter >> 48) & 0xFF)
        bytes[20] = UInt8((counter >> 40) & 0xFF)
        bytes[21] = UInt8((counter >> 32) & 0xFF)
        bytes[22] = UInt8((counter >> 24) & 0xFF)
        bytes[23] = UInt8((counter >> 16) & 0xFF)
        bytes[24] = UInt8((counter >> 8) & 0xFF)
        bytes[25] = UInt8(counter & 0xFF)
        return bytes
    }

    static func decode(_ bytes: [UInt8]) throws -> UdpMediaHeader {
        guard bytes.count >= Self.headerSize else {
            throw UdpMediaException.truncatedHeader
        }
        guard bytes[0] == 1 else {
            throw UdpMediaException.unsupportedVersion(bytes[0])
        }
        let frameId: UInt32 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) |
            (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
        let packetIndex: UInt16 = (UInt16(bytes[6]) << 8) | UInt16(bytes[7])
        let packetCount: UInt16 = (UInt16(bytes[8]) << 8) | UInt16(bytes[9])
        let captureTimeUs: UInt64 = (UInt64(bytes[10]) << 56) | (UInt64(bytes[11]) << 48) |
            (UInt64(bytes[12]) << 40) | (UInt64(bytes[13]) << 32) |
            (UInt64(bytes[14]) << 24) | (UInt64(bytes[15]) << 16) |
            (UInt64(bytes[16]) << 8) | UInt64(bytes[17])
        let counter: UInt64 = (UInt64(bytes[18]) << 56) | (UInt64(bytes[19]) << 48) |
            (UInt64(bytes[20]) << 40) | (UInt64(bytes[21]) << 32) |
            (UInt64(bytes[22]) << 24) | (UInt64(bytes[23]) << 16) |
            (UInt64(bytes[24]) << 8) | UInt64(bytes[25])
        return UdpMediaHeader(
            flags: bytes[1],
            frameId: frameId,
            packetIndex: packetIndex,
            packetCount: packetCount,
            captureTimeUs: captureTimeUs,
            counter: counter,
        )
    }
}

enum UdpMediaException: Error {
    case truncatedHeader
    case unsupportedVersion(UInt8)
}
