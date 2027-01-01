import Foundation
import AppKit
import CryptoKit
import os

/// Shared clipboard transfer limits. Both peers enforce these after decoding
/// and before allocating, hashing or sending payloads.
enum ClipboardLimits {
    static let maxTextBytes = 1_048_576
    static let maxImageBytes = 10_485_760
    static let inlineMaxBytes = 262_144
    static let chunkBytes = 65_536
    static let maxFormats = 3
    static let maxMessageBytes = 2 * 1024 * 1024
}

/// Polls NSPasteboard.general.changeCount (~300 ms) and reports local changes.
/// After a remote write, the handler records the resulting changeCount and the
/// poller ignores exactly that one change to avoid echo loops.
/// All state is confined to the main thread.
final class ClipboardPoller {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "ClipboardPoller")
    private static let defaultInterval: TimeInterval = 0.3

    private let pasteboard: NSPasteboard
    private let interval: TimeInterval
    private var timer: DispatchSourceTimer?
    private var lastChangeCount: Int = -1
    /// changeCount produced by a remote write; ignored exactly once.
    var suppressedChangeCount: Int?

    var isEnabled = false
    var onChange: (() -> Void)?

    init(pasteboard: NSPasteboard = .general,
         interval: TimeInterval = ClipboardPoller.defaultInterval) {
        self.pasteboard = pasteboard
        self.interval = interval
    }

    deinit {
        timer?.setEventHandler {}
        timer?.cancel()
    }

    func start() {
        onMain { [weak self] in self?._start() }
    }

    func stop() {
        onMain { [weak self] in self?._stop() }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func _start() {
        guard timer == nil else { return }
        lastChangeCount = pasteboard.changeCount
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval,
                       repeating: interval,
                       leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func _stop() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        guard isEnabled else { return }
        let count = pasteboard.changeCount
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

/// Canonical pasteboard contents ready for transfer.
struct PasteboardSnapshot {
    let formats: [ClipboardFormat]
}

struct PasteboardContent {
    var textData: Data?
    var htmlData: Data?
    var pngData: Data?
    var tiffData: Data?
}

/// Pasteboard read permission state for this app.
enum PasteboardAccessStatus: Equatable {
    case allowed
    case ask
    case denied
    case unknown
}

@available(macOS 15.4, *)
func pasteboardAccessStatus(for behavior: NSPasteboard.AccessBehavior) -> PasteboardAccessStatus {
    switch behavior {
    case .alwaysAllow:
        return .allowed
    case .default, .ask:
        return .ask
    case .alwaysDeny:
        return .denied
    @unknown default:
        return .unknown
    }
}

/// On macOS 15.4+ the General pasteboard reports whether the user allows,
/// asks about, or denies programmatic reads. Older systems always allow.
func currentPasteboardAccessStatus() -> PasteboardAccessStatus {
    if #available(macOS 15.4, *) {
        return pasteboardAccessStatus(for: NSPasteboard.general.accessBehavior)
    }
    return .allowed
}

/// Current pasteboard privacy markers, from nspasteboard.org.
func isPrivatePasteboard(types: [NSPasteboard.PasteboardType]) -> Bool {
    let markers: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
    ]
    return types.contains { markers.contains($0.rawValue) }
}

/// Reads the current pasteboard into canonical formats (text/plain,
/// text/html, image/png). Returns nil when empty, private or unsupported.
func readPasteboardSnapshot() -> PasteboardSnapshot? {
    let pasteboard = NSPasteboard.general
    let types = pasteboard.types ?? []
    guard !types.isEmpty else { return nil }
    if isPrivatePasteboard(types: types) {
        os_log("ClipboardPoller: skipping concealed/transient pasteboard",
               log: OSLog(subsystem: "com.mirroring.macos", category: "ClipboardPoller"),
               type: .info)
        return nil
    }

    let content = PasteboardContent(
        textData: types.contains(.string) ? pasteboard.data(forType: .string) : nil,
        htmlData: types.contains(.html) ? pasteboard.data(forType: .html) : nil,
        pngData: types.contains(.png) ? pasteboard.data(forType: .png) : nil,
        tiffData: types.contains(.tiff) ? pasteboard.data(forType: .tiff) : nil
    )
    return makePasteboardSnapshot(from: content, tiffToPNG: convertTIFFToPNG)
}

/// Normalizes raw pasteboard data into canonical formats, dropping oversized
/// entries before hashing. TIFF is used only when PNG is absent.
func makePasteboardSnapshot(
    from content: PasteboardContent,
    tiffToPNG: (Data) -> Data?
) -> PasteboardSnapshot? {
    var formats: [ClipboardFormat] = []
    let log = OSLog(subsystem: "com.mirroring.macos", category: "ClipboardPoller")

    if let text = content.textData {
        if text.count <= ClipboardLimits.maxTextBytes {
            formats.append(makeClipboardFormat(mime: "text/plain", data: text))
        } else {
            os_log("ClipboardPoller: skipping oversized text/plain bytes=%{public}d limit=%{public}d",
                   log: log, type: .info, text.count, ClipboardLimits.maxTextBytes)
        }
    }
    if let html = content.htmlData {
        if html.count <= ClipboardLimits.maxTextBytes {
            formats.append(makeClipboardFormat(mime: "text/html", data: html))
        } else {
            os_log("ClipboardPoller: skipping oversized text/html bytes=%{public}d limit=%{public}d",
                   log: log, type: .info, html.count, ClipboardLimits.maxTextBytes)
        }
    }
    let png = content.pngData ?? content.tiffData.flatMap(tiffToPNG)
    if let png = png {
        if png.count <= ClipboardLimits.maxImageBytes {
            formats.append(makeClipboardFormat(mime: "image/png", data: png))
        } else {
            os_log("ClipboardPoller: skipping oversized image/png bytes=%{public}d limit=%{public}d",
                   log: log, type: .info, png.count, ClipboardLimits.maxImageBytes)
        }
    }

    guard !formats.isEmpty else { return nil }
    return PasteboardSnapshot(formats: formats)
}

private func makeClipboardFormat(mime: String, data: Data) -> ClipboardFormat {
    let hash = Data(SHA256.hash(data: data)).compactMap { String(format: "%02x", $0) }.joined()
    return ClipboardFormat(mime: mime, size: data.count, sha256: hash, data: data)
}

private func convertTIFFToPNG(_ data: Data) -> Data? {
    guard let bitmap = NSBitmapImageRep(data: data) else { return nil }
    return bitmap.representation(using: .png, properties: [:])
}

/// Splits data into 64 KB chunks.
private func chunkData(_ data: Data, chunkSize: Int = ClipboardLimits.chunkBytes) -> [Data] {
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
    var chunkCounts: [Int] = []
    var allChunks: [ClipboardChunk] = []

    for (i, fmt) in snapshot.formats.enumerated() {
        let needsChunks = (fmt.size > ClipboardLimits.inlineMaxBytes) || (fmt.mime == "image/png")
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
            chunkCounts.append(chunks.count)
            formats.append(ClipboardFormat(
                mime: fmt.mime,
                size: fmt.size,
                sha256: fmt.sha256,
                data: nil // not inlined
            ))
        } else {
            chunkCounts.append(0)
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
        chunkCounts: chunkCounts
    )
    return (sync, allChunks)
}
