import Foundation
import AppKit
import CryptoKit
import os

/// Polls NSPasteboard.general.changeCount (~300 ms) and reports local changes.
/// After a remote write, the handler records the resulting changeCount and the
/// poller ignores exactly that one change to avoid echo loops.
final class ClipboardPoller {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "ClipboardPoller")
    private static let interval: TimeInterval = 0.3

    private let queue = DispatchQueue(label: "com.mirroring.macos.clipboard")
    private var timer: Timer?
    private var lastChangeCount: Int = -1
    /// changeCount produced by a remote write; ignored exactly once.
    var suppressedChangeCount: Int?

    var isEnabled = false
    var onChange: (() -> Void)?

    func start() {
        queue.async { [weak self] in
            self?._start()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?._stop()
        }
    }

    private func _start() {
        guard timer == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        let timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            self?._tick()
        }
        RunLoop.current.add(timer, forMode: .common)
        self.timer = timer
    }

    private func _stop() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func _tick() {
        guard isEnabled else { return }
        let count = NSPasteboard.general.changeCount
        guard count != lastChangeCount else { return }
        // Ignore the change produced by our own remote write.
        if let suppressed = suppressedChangeCount, count == suppressed {
            suppressedChangeCount = nil
            lastChangeCount = count
            os_log("ClipboardPoller: ignoring remote-write changeCount=%{public}d",
                   log: Self.log, type: .info, count)
            return
        }
        lastChangeCount = count
        os_log("ClipboardPoller: local change detected changeCount=%{public}d",
               log: Self.log, type: .info, count)
        onChange?()
    }
}

/// Reads available flavors from NSPasteboard.general, skipping ConcealedType
/// and TransientType items. Returns the primary flavor data and all formats.
struct PasteboardSnapshot {
    let primaryData: Data
    let primaryMime: String
    let formats: [ClipboardFormat]
}

/// Reads the current pasteboard contents into ClipboardFormat entries.
/// Skips ConcealedType and TransientType items.
func readPasteboardSnapshot() -> PasteboardSnapshot? {
    let pasteboard = NSPasteboard.general
    let types = pasteboard.types ?? []

    // Skip concealed and transient items.
    let filteredTypes = types.filter {
        $0.rawValue != "NSConcealedPboardType" &&
        $0.rawValue != "NSTransientType"
    }
    guard !filteredTypes.isEmpty else { return nil }

    // Determine primary flavor: text/plain > text/html > image/png > first available
    let primaryType: NSPasteboard.PasteboardType
    if filteredTypes.contains(.string) {
        primaryType = .string
    } else if filteredTypes.contains(NSPasteboard.PasteboardType(rawValue: "text/html")) {
        primaryType = NSPasteboard.PasteboardType(rawValue: "text/html")
    } else if filteredTypes.contains(.png) {
        primaryType = .png
    } else {
        primaryType = filteredTypes[0]
    }

    guard let primaryData = pasteboard.data(forType: primaryType) else { return nil }
    let primaryMime: String
    if primaryType == .string { primaryMime = "text/plain" }
    else if primaryType.rawValue == "text/html" { primaryMime = "text/html" }
    else if primaryType == .png { primaryMime = "image/png" }
    else { primaryMime = primaryType.rawValue }

    var formats: [ClipboardFormat] = []
    for type in filteredTypes {
        guard let data = pasteboard.data(forType: type) else { continue }
        let mime: String
        switch type {
        case .string: mime = "text/plain"
        case NSPasteboard.PasteboardType(rawValue: "text/html"): mime = "text/html"
        case .png: mime = "image/png"
        default: mime = type.rawValue
        }
        let hash = Data(SHA256.hash(data: data)).compactMap { String(format: "%02x", $0) }.joined()
        formats.append(ClipboardFormat(mime: mime, size: data.count, sha256: hash, data: data))
    }

    return PasteboardSnapshot(primaryData: primaryData, primaryMime: primaryMime, formats: formats)
}

/// Splits data into 64 KB chunks.
private func chunkData(_ data: Data, chunkSize: Int = 65_536) -> [Data] {
    var chunks: [Data] = []
    var offset = 0
    while offset < data.count {
        let length = min(chunkSize, data.count - offset)
        chunks.append(data.subdata(in: offset..<(offset + length)))
        offset += length
    }
    return chunks
}

/// Builds a ClipboardSync header and ClipboardChunk array from a pasteboard snapshot.
/// Text <= 256 KB is inlined; images and larger text are chunked.
func buildClipboardTransfer(
    clipId: String,
    origin: String,
    deviceId: String,
    sessionId: String?,
    snapshot: PasteboardSnapshot
) -> (sync: ClipboardSync, chunks: [ClipboardChunk]) {
    var formats: [ClipboardFormat] = []
    var allChunks: [ClipboardChunk] = []
    var totalChunks = 0

    for (i, fmt) in snapshot.formats.enumerated() {
        let needsChunks = (fmt.size > 262_144) || (fmt.mime == "image/png")
        if needsChunks, let data = fmt.data {
            let chunks = chunkData(data)
            var chunkIndex = 0
            for chunk in chunks {
                let chunkHash = Data(SHA256.hash(data: chunk)).compactMap { String(format: "%02x", $0) }.joined()
                allChunks.append(ClipboardChunk(
                    version: SignalingParser.version,
                    deviceId: deviceId,
                    sessionId: sessionId,
                    clipId: clipId,
                    formatIndex: i,
                    index: chunkIndex,
                    total: chunks.count,
                    data: chunk,
                    sha256: chunkHash
                ))
                chunkIndex += 1
            }
            totalChunks += chunks.count
            formats.append(ClipboardFormat(
                mime: fmt.mime,
                size: fmt.size,
                sha256: fmt.sha256,
                data: nil // not inlined
            ))
        } else {
            formats.append(fmt) // inline
        }
    }

    let sync = ClipboardSync(
        version: SignalingParser.version,
        deviceId: deviceId,
        sessionId: sessionId,
        clipId: clipId,
        origin: origin,
        formats: formats,
        totalChunks: totalChunks
    )
    return (sync, allChunks)
}
