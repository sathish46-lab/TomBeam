import Foundation

enum H264Nal {
    static func type(_ nal: [UInt8]) -> Int {
        guard let first = nal.first else { return 0 }
        return Int(first & 0x1F)
    }

    static func splitAnnexB(_ data: [UInt8]) -> [[UInt8]] {
        var starts: [(prefix: Int, payload: Int)] = []
        var i = 0
        while i + 3 <= data.count {
            if data[i] == 0 && data[i + 1] == 0 {
                if data[i + 2] == 1 {
                    starts.append((i, i + 3))
                    i += 3
                    continue
                }
                if i + 4 <= data.count && data[i + 2] == 0 && data[i + 3] == 1 {
                    starts.append((i, i + 4))
                    i += 4
                    continue
                }
            }
            i += 1
        }
        var nals: [[UInt8]] = []
        for index in starts.indices {
            let payloadStart = starts[index].payload
            let nextPrefix = index + 1 < starts.count ? starts[index + 1].prefix : data.count
            if nextPrefix > payloadStart {
                nals.append(Array(data[payloadStart..<nextPrefix]))
            }
        }
        return nals
    }

    /// Convert NAL units to AVCC (4-byte big-endian length prefixes) for VideoToolbox.
    static func toAVCC(_ nals: [[UInt8]]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(nals.reduce(0) { $0 + $1.count + 4 })
        for nal in nals {
            let length = UInt32(nal.count)
            output.append(UInt8((length >> 24) & 0xFF))
            output.append(UInt8((length >> 16) & 0xFF))
            output.append(UInt8((length >> 8) & 0xFF))
            output.append(UInt8(length & 0xFF))
            output.append(contentsOf: nal)
        }
        return output
    }
}

struct H264Fragment {
    let flags: UInt8
    let fragmentIndex: UInt16
    let fragmentCount: UInt16
    let payload: [UInt8]
}

struct VideoFrame {
    let timestamp: UInt32
    let frameSequence: UInt32
    let keyframe: Bool
    let nals: [[UInt8]]
}

struct DepacketizeResult {
    let frame: VideoFrame?
    let needsKeyframe: Bool

    init(frame: VideoFrame? = nil, needsKeyframe: Bool = false) {
        self.frame = frame
        self.needsKeyframe = needsKeyframe
    }
}

final class H264Packetizer {
    private let maxPayloadSize: Int

    init(maxPayloadSize: Int = MediaWire.maxPayloadSize) {
        self.maxPayloadSize = maxPayloadSize
    }

    func packetize(nals: [[UInt8]], keyframe: Bool) -> [H264Fragment] {
        let cleaned = nals.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return [] }

        var payloads: [[UInt8]] = []
        let spsIndex = cleaned.firstIndex { H264Nal.type($0) == 7 }
        let ppsIndex = cleaned.firstIndex { H264Nal.type($0) == 8 }
        var includedSTAP = false

        if let spsIndex, let ppsIndex {
            var stap: [UInt8] = [0x78]
            var fits = true
            for index in [spsIndex, ppsIndex] {
                let nal = cleaned[index]
                guard nal.count <= Int(UInt16.max) else { fits = false; break }
                stap.append(UInt8((nal.count >> 8) & 0xFF))
                stap.append(UInt8(nal.count & 0xFF))
                stap.append(contentsOf: nal)
            }
            if fits && stap.count <= maxPayloadSize {
                payloads.append(stap)
                includedSTAP = true
            }
        }

        for (index, nal) in cleaned.enumerated() {
            if includedSTAP && (index == spsIndex || index == ppsIndex) { continue }
            if nal.count <= maxPayloadSize {
                payloads.append(nal)
                continue
            }
            let maxChunk = maxPayloadSize - 2
            let indicator = (nal[0] & 0xE0) | 28
            let nalType = nal[0] & 0x1F
            var offset = 1
            var first = true
            while offset < nal.count {
                let chunk = min(maxChunk, nal.count - offset)
                let last = offset + chunk >= nal.count
                var payload: [UInt8] = [0, 0]
                payload.reserveCapacity(chunk + 2)
                payload[0] = indicator
                var fuHeader = nalType
                if first { fuHeader |= 0x80 }
                if last { fuHeader |= 0x40 }
                payload[1] = fuHeader
                payload.append(contentsOf: nal[offset..<(offset + chunk)])
                payloads.append(payload)
                offset += chunk
                first = false
            }
        }

        let count = payloads.count
        guard count > 0, count <= Int(UInt16.max) else { return [] }
        return payloads.enumerated().map { index, payload in
            var flags: UInt8 = 0
            if keyframe { flags |= MediaWire.flagKeyframe }
            if index == count - 1 { flags |= MediaWire.flagEndOfFrame }
            return H264Fragment(
                flags: flags,
                fragmentIndex: UInt16(index),
                fragmentCount: UInt16(count),
                payload: payload
            )
        }
    }
}

final class H264Depacketizer {
    private var lastFrameSeq: UInt32?
    private var active = false
    private var completed = false
    private var currentTimestamp: UInt32 = 0
    private var currentKeyframe = false
    private var currentCount = 0
    private var fragments: [[UInt8]?] = []
    private var received = 0
    private var sawEnd = false
    private var corrupted = false

    func push(header: MediaHeader, payload: [UInt8]) -> DepacketizeResult {
        guard header.type == MediaWire.typeVideo else { return DepacketizeResult() }
        var needsKeyframe = false

        if let last = lastFrameSeq {
            if header.frameSequence != last {
                if active && !completed && (!frameIsComplete() || corrupted) {
                    needsKeyframe = true
                }
                if ((last &+ 1) & 0xFFFF_FFFF) != header.frameSequence {
                    needsKeyframe = true
                }
                startFrame(header)
            } else if !active {
                return DepacketizeResult()
            }
        } else {
            startFrame(header)
        }

        guard header.fragmentCount > 0, header.fragmentCount <= 4096,
              header.fragmentIndex < header.fragmentCount,
              Int(header.fragmentCount) == currentCount else {
            corrupted = true
            return DepacketizeResult(needsKeyframe: true)
        }
        let index = Int(header.fragmentIndex)
        if fragments[index] != nil { return DepacketizeResult(needsKeyframe: needsKeyframe) }
        fragments[index] = payload
        received += 1
        if header.flags & MediaWire.flagEndOfFrame != 0 { sawEnd = true }

        guard frameIsComplete() else {
            return DepacketizeResult(needsKeyframe: needsKeyframe)
        }
        guard let nals = assemble() else {
            active = false
            corrupted = false
            return DepacketizeResult(needsKeyframe: true)
        }
        let frame = VideoFrame(
            timestamp: currentTimestamp,
            frameSequence: header.frameSequence,
            keyframe: currentKeyframe,
            nals: nals
        )
        active = false
        completed = true
        return DepacketizeResult(frame: frame, needsKeyframe: needsKeyframe)
    }

    private func startFrame(_ header: MediaHeader) {
        lastFrameSeq = header.frameSequence
        active = true
        completed = false
        currentTimestamp = header.timestamp
        currentKeyframe = header.flags & MediaWire.flagKeyframe != 0
        currentCount = Int(header.fragmentCount)
        fragments = currentCount > 0 && currentCount <= 4096
            ? [[UInt8]?](repeating: nil, count: currentCount)
            : []
        received = 0
        sawEnd = false
        corrupted = false
    }

    private func frameIsComplete() -> Bool {
        currentCount > 0 && received == currentCount && sawEnd && !corrupted && fragments.count == currentCount
    }

    private func assemble() -> [[UInt8]]? {
        guard !corrupted, fragments.count == currentCount else { return nil }
        var nals: [[UInt8]] = []
        var fu: [UInt8] = []
        var inFu = false

        for index in 0..<currentCount {
            guard let payload = fragments[index], let first = payload.first else { return nil }
            let nalType = Int(first & 0x1F)
            switch nalType {
            case 24:
                if inFu { return nil }
                var pos = 1
                while pos < payload.count {
                    guard pos + 2 <= payload.count else { return nil }
                    let len = (Int(payload[pos]) << 8) | Int(payload[pos + 1])
                    pos += 2
                    guard len > 0, pos + len <= payload.count else { return nil }
                    nals.append(Array(payload[pos..<(pos + len)]))
                    pos += len
                }
            case 28:
                guard payload.count >= 3 else { return nil }
                let indicator = payload[0]
                let fuHeader = payload[1]
                let start = fuHeader & 0x80 != 0
                let end = fuHeader & 0x40 != 0
                let originalType = fuHeader & 0x1F
                if start {
                    if inFu { return nil }
                    inFu = true
                    fu = [(indicator & 0xE0) | originalType]
                } else if !inFu {
                    return nil
                }
                fu.append(contentsOf: payload[2...])
                if end {
                    nals.append(fu)
                    inFu = false
                    fu = []
                }
            case 1...23:
                if inFu { return nil }
                nals.append(payload)
            default:
                return nil
            }
        }
        if inFu || nals.isEmpty { return nil }
        return nals
    }
}
