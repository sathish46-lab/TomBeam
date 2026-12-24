import XCTest
@testable import Mirroring

final class MediaPipelineTest: XCTestCase {
    private let keyHex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    private let saltHex = "a1b2c3d4"
    private let ssrc: UInt32 = 0x12345678

    private func header(
        type: UInt8 = MediaWire.typeVideo,
        flags: UInt8 = 0,
        codec: UInt8 = MediaWire.codecH264,
        sequence: UInt32 = 1,
        timestamp: UInt32 = 90000,
        frameSequence: UInt32 = 1,
        fragmentIndex: UInt16 = 0,
        fragmentCount: UInt16 = 1,
        payloadLength: UInt16 = 0
    ) -> MediaHeader {
        MediaHeader(
            type: type, flags: flags, codec: codec, sequence: sequence,
            timestamp: timestamp, ssrc: ssrc, frameSequence: frameSequence,
            fragmentIndex: fragmentIndex, fragmentCount: fragmentCount,
            payloadLength: payloadLength
        )
    }

    func testHeaderRoundTripAndBadVersion() throws {
        let original = header(flags: MediaWire.flagKeyframe | MediaWire.flagEndOfFrame, payloadLength: 1156)
        var encoded = original.encode()
        XCTAssertEqual(encoded.count, MediaWire.headerSize)
        XCTAssertEqual(try MediaHeader.decode(encoded), original)
        encoded[0] = 2
        XCTAssertThrowsError(try MediaHeader.decode(encoded))
    }

    func testCryptoRoundTripAndTamperDetection() throws {
        let crypto = try MediaCrypto(keyHex: keyHex, saltHex: saltHex)
        let payload = (0..<321).map { UInt8($0 & 0xFF) }
        let h = header(payloadLength: UInt16(payload.count))
        let sealed = try crypto.seal(header: h, payload: payload)
        XCTAssertEqual(sealed.count, MediaWire.headerSize + payload.count + MediaWire.tagSize)
        let opened = try crypto.open(sealed)
        XCTAssertEqual(opened.header, h)
        XCTAssertEqual(opened.payload, payload)

        var tampered = sealed
        tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try crypto.open(tampered))

        let wrongKey = try MediaCrypto(keyHex: String(repeating: "ff", count: 32), saltHex: saltHex)
        XCTAssertThrowsError(try wrongKey.open(sealed))
    }

    func testNonceUsesSequenceAndSsrc() throws {
        let crypto = try MediaCrypto(keyHex: keyHex, saltHex: saltHex)
        let payload: [UInt8] = [1, 2, 3]
        let first = try crypto.seal(header: header(sequence: 1, payloadLength: 3), payload: payload)
        let second = try crypto.seal(header: header(sequence: 2, payloadLength: 3), payload: payload)
        XCTAssertNotEqual(first, second)
        let repeatSeal = try crypto.seal(header: header(sequence: 1, payloadLength: 3), payload: payload)
        XCTAssertEqual(first, repeatSeal)
    }

    func testReplayWindow() {
        let window = ReplayWindow(windowSize: 8)
        XCTAssertTrue(window.accept(10))
        XCTAssertFalse(window.accept(10))
        XCTAssertTrue(window.accept(12))
        XCTAssertTrue(window.accept(11))
        XCTAssertFalse(window.accept(11))
        XCTAssertTrue(window.accept(20))
        XCTAssertFalse(window.accept(11))
        XCTAssertTrue(window.accept(19))
    }

    func testAnnexBSplitter() {
        let data: [UInt8] = [
            0, 0, 0, 1, 0x67, 1, 2,
            0, 0, 1, 0x68, 3, 4,
            0, 0, 0, 1, 0x65, 5, 6, 7,
        ]
        let nals = H264Nal.splitAnnexB(data)
        XCTAssertEqual(nals.count, 3)
        XCTAssertEqual(nals[0], [0x67, 1, 2])
        XCTAssertEqual(nals[1], [0x68, 3, 4])
        XCTAssertEqual(nals[2], [0x65, 5, 6, 7])
    }

    func testSingleNalRoundTrip() {
        let nal: [UInt8] = [0x41, 9, 8, 7, 6]
        let fragments = H264Packetizer().packetize(nals: [nal], keyframe: false)
        XCTAssertEqual(fragments.count, 1)
        XCTAssertEqual(fragments[0].flags, MediaWire.flagEndOfFrame)
        let depacketizer = H264Depacketizer()
        let result = depacketizer.push(
            header: header(flags: fragments[0].flags, payloadLength: UInt16(fragments[0].payload.count)),
            payload: fragments[0].payload
        )
        let frame = try? XCTUnwrap(result.frame)
        XCTAssertEqual(frame?.keyframe, false)
        XCTAssertEqual(frame?.nals.count, 1)
        XCTAssertEqual(frame?.nals.first, nal)
    }

    func testStapAAndFuaRoundTrip() {
        let sps: [UInt8] = [0x67, 0x42, 0xC0, 0x1F]
        let pps: [UInt8] = [0x68, 0xCE, 0x3C, 0x80]
        let idr = (0..<3000).map { i -> UInt8 in i == 0 ? 0x65 : UInt8(i & 0xFF) }
        let fragments = H264Packetizer().packetize(nals: [sps, pps, idr], keyframe: true)
        XCTAssertGreaterThan(fragments.count, 2)
        XCTAssertTrue(fragments.allSatisfy { $0.payload.count <= MediaWire.maxPayloadSize })
        XCTAssertTrue(fragments.allSatisfy { $0.flags & MediaWire.flagKeyframe != 0 })
        XCTAssertTrue(fragments.last!.flags & MediaWire.flagEndOfFrame != 0)

        let depacketizer = H264Depacketizer()
        var result = DepacketizeResult()
        for fragment in fragments {
            result = depacketizer.push(
                header: header(
                    flags: fragment.flags,
                    timestamp: 90000,
                    frameSequence: 1,
                    fragmentIndex: fragment.fragmentIndex,
                    fragmentCount: fragment.fragmentCount,
                    payloadLength: UInt16(fragment.payload.count)
                ),
                payload: fragment.payload
            )
        }
        let frame = try? XCTUnwrap(result.frame)
        XCTAssertEqual(frame?.keyframe, true)
        XCTAssertEqual(frame?.nals.count, 3)
        XCTAssertEqual(frame?.nals[0], sps)
        XCTAssertEqual(frame?.nals[1], pps)
        XCTAssertEqual(frame?.nals[2], idr)
    }

    func testMissingFragmentOrFrameGapRequiresKeyframe() {
        let sps: [UInt8] = [0x67, 0x42]
        let pps: [UInt8] = [0x68, 0xCE]
        let idr = (0..<300).map { i -> UInt8 in i == 0 ? 0x65 : UInt8(i & 0xFF) }
        let fragments = H264Packetizer(maxPayloadSize: 80).packetize(nals: [sps, pps, idr], keyframe: true)
        XCTAssertGreaterThanOrEqual(fragments.count, 4)

        let depacketizer = H264Depacketizer()
        var seq: UInt32 = 1
        for fragment in fragments.prefix(2) {
            let result = depacketizer.push(
                header: header(
                    flags: fragment.flags, sequence: seq, frameSequence: 1,
                    fragmentIndex: fragment.fragmentIndex, fragmentCount: fragment.fragmentCount,
                    payloadLength: UInt16(fragment.payload.count)
                ),
                payload: fragment.payload
            )
            XCTAssertNil(result.frame)
            seq += 1
        }
        let next = H264Packetizer().packetize(nals: [[0x41, 1, 2, 3]], keyframe: false)[0]
        let result = depacketizer.push(
            header: header(
                flags: next.flags, sequence: seq, frameSequence: 3,
                fragmentIndex: 0, fragmentCount: 1, payloadLength: UInt16(next.payload.count)
            ),
            payload: next.payload
        )
        XCTAssertTrue(result.needsKeyframe)
    }

    func testEmptyNalsProduceNoFragments() {
        XCTAssertTrue(H264Packetizer().packetize(nals: [], keyframe: true).isEmpty)
        XCTAssertTrue(H264Packetizer().packetize(nals: [[UInt8]()], keyframe: true).isEmpty)
    }
}
