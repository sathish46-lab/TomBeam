import XCTest
import AppKit
import CryptoKit
@testable import Mirroring

final class ClipboardSessionHandlerTest: XCTestCase {

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: MirroringSessionHandler.clipboardSendEnabledKey)
        UserDefaults.standard.removeObject(forKey: MirroringSessionHandler.clipboardReceiveEnabledKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: MirroringSessionHandler.clipboardSendEnabledKey)
        UserDefaults.standard.removeObject(forKey: MirroringSessionHandler.clipboardReceiveEnabledKey)
        super.tearDown()
    }

    // MARK: - Private pasteboard markers

    func testIsPrivatePasteboardConcealed() {
        let types: [NSPasteboard.PasteboardType] = [
            .string,
            NSPasteboard.PasteboardType(rawValue: "org.nspasteboard.ConcealedType")
        ]
        XCTAssertTrue(isPrivatePasteboard(types: types))
    }

    func testIsPrivatePasteboardTransient() {
        let types: [NSPasteboard.PasteboardType] = [
            .string,
            NSPasteboard.PasteboardType(rawValue: "org.nspasteboard.TransientType")
        ]
        XCTAssertTrue(isPrivatePasteboard(types: types))
    }

    func testIsPrivatePasteboardNormal() {
        let types: [NSPasteboard.PasteboardType] = [.string, .html]
        XCTAssertFalse(isPrivatePasteboard(types: types))
    }

    func testIsPrivatePasteboardEmpty() {
        XCTAssertFalse(isPrivatePasteboard(types: []))
    }

    // MARK: - Settings load at startup

    func testSettingsLoadSendEnabled() {
        UserDefaults.standard.set(true, forKey: MirroringSessionHandler.clipboardSendEnabledKey)
        UserDefaults.standard.set(false, forKey: MirroringSessionHandler.clipboardReceiveEnabledKey)

        let handler = MirroringSessionHandler()
        XCTAssertTrue(handler.clipboardSendEnabled, "send setting should load at startup")
        XCTAssertFalse(handler.clipboardReceiveEnabled, "receive setting should load at startup")
    }

    func testSettingsLoadReceiveEnabled() {
        UserDefaults.standard.set(false, forKey: MirroringSessionHandler.clipboardSendEnabledKey)
        UserDefaults.standard.set(true, forKey: MirroringSessionHandler.clipboardReceiveEnabledKey)

        let handler = MirroringSessionHandler()
        XCTAssertFalse(handler.clipboardSendEnabled, "send setting should load at startup")
        XCTAssertTrue(handler.clipboardReceiveEnabled, "receive setting should load at startup")
    }

    func testSettingsLoadBothDisabledByDefault() {
        UserDefaults.standard.removeObject(forKey: MirroringSessionHandler.clipboardSendEnabledKey)
        UserDefaults.standard.removeObject(forKey: MirroringSessionHandler.clipboardReceiveEnabledKey)

        let handler = MirroringSessionHandler()
        XCTAssertFalse(handler.clipboardSendEnabled, "send should default off")
        XCTAssertFalse(handler.clipboardReceiveEnabled, "receive should default off")
    }

    // MARK: - App Nap activity lifecycle

    func testAppNapActivityBeginsWhenSendEnabled() {
        let handler = MirroringSessionHandler()
        XCTAssertNil(handler.clipboardActivity, "no activity while both directions off")

        handler.setClipboardSendEnabled(true)
        XCTAssertNotNil(handler.clipboardActivity, "App Nap activity should begin when send enabled")

        handler.setClipboardSendEnabled(false)
        XCTAssertNil(handler.clipboardActivity, "App Nap activity should end when send disabled")
    }

    func testAppNapActivityBeginsWhenReceiveEnabled() {
        let handler = MirroringSessionHandler()
        XCTAssertNil(handler.clipboardActivity, "no activity while both directions off")

        handler.setClipboardReceiveEnabled(true)
        XCTAssertNotNil(handler.clipboardActivity, "App Nap activity should begin when receive enabled")

        handler.setClipboardReceiveEnabled(false)
        XCTAssertNil(handler.clipboardActivity, "App Nap activity should end when receive disabled")
    }

    func testAppNapActivityStaysAliveWhenOneDirectionRemains() {
        let handler = MirroringSessionHandler()
        handler.setClipboardSendEnabled(true)
        XCTAssertNotNil(handler.clipboardActivity)

        handler.setClipboardReceiveEnabled(true)
        XCTAssertNotNil(handler.clipboardActivity)

        handler.setClipboardSendEnabled(false)
        XCTAssertNotNil(handler.clipboardActivity, "activity should persist while receive still enabled")

        handler.setClipboardReceiveEnabled(false)
        XCTAssertNil(handler.clipboardActivity, "activity should end when both disabled")
    }

    // MARK: - Clipboard status

    func testClipboardStatusStartsOffWhenBothDisabled() {
        let handler = MirroringSessionHandler()
        XCTAssertEqual(handler.clipboardStatus, .off)
    }

    func testClipboardReceiveOnlyStatusBecomesReady() {
        let handler = MirroringSessionHandler()
        handler.setClipboardReceiveEnabled(true)
        XCTAssertEqual(handler.clipboardStatus, .ready)

        handler.setClipboardReceiveEnabled(false)
        XCTAssertEqual(handler.clipboardStatus, .off)
    }

    @available(macOS 15.4, *)
    func testPasteboardAccessStatusMapping() {
        XCTAssertEqual(pasteboardAccessStatus(for: .alwaysAllow), .allowed)
        XCTAssertEqual(pasteboardAccessStatus(for: .default), .ask)
        XCTAssertEqual(pasteboardAccessStatus(for: .ask), .ask)
        XCTAssertEqual(pasteboardAccessStatus(for: .alwaysDeny), .denied)
    }

    // MARK: - Pasteboard snapshot pure functions

    func testMakePasteboardSnapshotTextOnly() {
        let content = PasteboardContent(textData: "hello".data(using: .utf8), htmlData: nil, pngData: nil, tiffData: nil)
        let snapshot = makePasteboardSnapshot(from: content, tiffToPNG: { _ in nil })
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.formats.count, 1)
        XCTAssertEqual(snapshot?.formats.first?.mime, "text/plain")
    }

    func testMakePasteboardSnapshotDropsOversizedText() {
        let oversized = String(repeating: "x", count: ClipboardLimits.maxTextBytes + 1)
        let content = PasteboardContent(textData: oversized.data(using: .utf8), htmlData: nil, pngData: nil, tiffData: nil)
        let snapshot = makePasteboardSnapshot(from: content, tiffToPNG: { _ in nil })
        XCTAssertNil(snapshot, "oversized text should produce no formats")
    }

    func testBuildClipboardTransferPerFormatChunkCounts() {
        // 300_000 bytes > inlineMaxBytes (262_144), so it must be chunked.
        // ceil(300000 / 65536) = 5 chunks.
        let data = Data(repeating: 0x41, count: 300_000)
        let hash = Data(CryptoKit.SHA256.hash(data: data)).compactMap { String(format: "%02x", $0) }.joined()
        let fmt = ClipboardFormat(mime: "text/plain", size: data.count, sha256: hash, data: data)
        let (sync, chunks) = buildClipboardTransfer(
            clipId: "00000000-0000-0000-0000-000000000001",
            origin: "macos",
            deviceId: "mac-device-id",
            sessionId: nil,
            snapshot: PasteboardSnapshot(formats: [fmt])
        )
        XCTAssertEqual(sync.formats.count, 1)
        XCTAssertEqual(sync.chunkCounts.count, 1)
        XCTAssertEqual(sync.chunkCounts.first, 5, "300000 bytes in 65536 chunks = 5 chunks")
        XCTAssertEqual(chunks.count, 5)
    }
}
