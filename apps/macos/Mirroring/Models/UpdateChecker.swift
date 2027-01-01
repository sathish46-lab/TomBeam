import AppKit
import Foundation
import SwiftUI
import os
import Sparkle

/// Compares semantic version strings numerically (e.g. "0.10.0" > "0.9.0").
/// Equal versions return false — an equal version is not an update.
struct VersionComparator {
    static func isNewer(_ a: String, than b: String) -> Bool {
        let aParts = normalize(a).split(separator: ".").map { Int($0) ?? 0 }
        let bParts = normalize(b).split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(aParts.count, bParts.count) {
            let av = i < aParts.count ? aParts[i] : 0
            let bv = i < bParts.count ? bParts[i] : 0
            if av > bv { return true }
            if av < bv { return false }
        }
        return false
    }

    private static func normalize(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.first == "v" || trimmed.first == "V" {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }
}

enum UpdateCheckFrequency: String, CaseIterable, Identifiable {
    case atLaunch = "at_launch"
    case daily
    case weekly
    case monthly
    case silent
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .atLaunch: return "At launch"
        case .daily: return "Once a day"
        case .weekly: return "Once a week"
        case .monthly: return "Once a month"
        case .silent: return "Silent"
        case .never: return "Never"
        }
    }

    var detail: String {
        switch self {
        case .atLaunch: return "Checks every time Mirroring starts."
        case .daily: return "Checks at most once every 24 hours."
        case .weekly: return "Checks at most once every 7 days."
        case .monthly: return "Checks at most once every 30 days."
        case .silent: return "Checks quietly once a day and shows the result in Settings only."
        case .never: return "Turns off automatic checks. You can still check manually."
        }
    }
}

enum UpdateSchedule {
    static let day: TimeInterval = 24 * 60 * 60

    static func shouldAutoCheck(
        frequency: UpdateCheckFrequency,
        lastCheck: Date?,
        launchTime: Date,
        now: Date
    ) -> Bool {
        switch frequency {
        case .never:
            return false
        case .atLaunch:
            guard let lastCheck else { return true }
            return lastCheck < launchTime
        case .daily, .silent:
            return elapsed(lastCheck, interval: day, now: now)
        case .weekly:
            return elapsed(lastCheck, interval: 7 * day, now: now)
        case .monthly:
            return elapsed(lastCheck, interval: 30 * day, now: now)
        }
    }

    private static func elapsed(_ lastCheck: Date?, interval: TimeInterval, now: Date) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }
}

enum UpdateCardPhase: Equatable {
    case checking
    case updateAvailable
    case upToDate
    case error
    case downloading(progress: Double?)
    case preparing(progress: Double?)
    case installing
    case installed
}

struct UpdateCardModel: Equatable {
    let phase: UpdateCardPhase
    let currentVersion: String
    let latestVersion: String?
    let releaseURL: URL?
    let title: String?
    let message: String?

    init(
        phase: UpdateCardPhase,
        currentVersion: String,
        latestVersion: String? = nil,
        releaseURL: URL? = nil,
        title: String? = nil,
        message: String? = nil
    ) {
        self.phase = phase
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.releaseURL = releaseURL
        self.title = title
        self.message = message
    }

    var isProgressPhase: Bool {
        switch phase {
        case .downloading, .preparing:
            return true
        default:
            return false
        }
    }

    var allowsClose: Bool {
        switch phase {
        case .checking, .downloading, .preparing, .installing:
            return false
        case .updateAvailable, .upToDate, .error, .installed:
            return true
        }
    }
}

struct UpdateInfo: Equatable {
    let currentVersion: String
    let latestVersion: String
    let releaseURL: URL
}

@MainActor
final class UpdateChecker: NSObject, ObservableObject {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "UpdateChecker")
    private static let dayInterval: TimeInterval = 24 * 60 * 60

    @Published private(set) var latestVersion: String? = nil
    @Published private(set) var isUpdateAvailable = false
    @Published private(set) var isChecking = false
    @Published private(set) var card: UpdateCardModel? = nil
    @Published var frequency: UpdateCheckFrequency {
        didSet {
            guard frequency != oldValue else { return }
            defaults.set(frequency.rawValue, forKey: frequencyKey)
            if shouldAutoCheck() {
                autoCheck()
            }
        }
    }

    var showsUpdateInMenuBar: Bool {
        AppVariant.updatesEnabled && isUpdateAvailable && frequency != .silent && frequency != .never
    }

    private let defaults = UserDefaults.standard
    private let lastCheckKey = "updateCheckerLastCheck"
    private let latestVersionKey = "updateCheckerLatestVersion"
    private let frequencyKey = "updateCheckerFrequency"
    private let launchTime = Date()

    private var updater: SPUUpdater?
    private var pendingChoiceReply: ((SPUUserUpdateChoice) -> Void)?
    private var pendingAcknowledgement: (() -> Void)?
    private var currentUpdate: UpdateInfo?
    private var manualCheckActive = false
    private var informationOnlyUpdate = false
    private var downloadExpected: UInt64 = 0
    private var downloadReceived: UInt64 = 0
    private var cardWindow: NSPanel?

    override init() {
        let savedFrequency = UserDefaults.standard.string(forKey: "updateCheckerFrequency")
        frequency = UpdateCheckFrequency(rawValue: savedFrequency ?? "") ?? .daily
        super.init()
        guard AppVariant.updatesEnabled else { return }
        if let saved = defaults.string(forKey: latestVersionKey) {
            latestVersion = saved
        }
        updateAvailability()
        setupUpdater()
        if shouldAutoCheck() {
            autoCheck()
        }
    }

    private func setupUpdater() {
        guard AppVariant.updatesEnabled else { return }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        let bundle = Bundle.main
        let updater = SPUUpdater(
            hostBundle: bundle,
            applicationBundle: bundle,
            userDriver: self,
            delegate: self
        )
        updater.automaticallyChecksForUpdates = false
        updater.automaticallyDownloadsUpdates = false
        do {
            try updater.start()
        } catch {
            logError("UpdateChecker: Sparkle failed to start", error: error)
            return
        }
        self.updater = updater
    }

    private func shouldAutoCheck(now: Date = Date()) -> Bool {
        guard AppVariant.updatesEnabled else { return false }
        let lastCheck = defaults.double(forKey: lastCheckKey)
        let lastDate = lastCheck > 0 ? Date(timeIntervalSince1970: lastCheck) : nil
        return UpdateSchedule.shouldAutoCheck(
            frequency: frequency,
            lastCheck: lastDate,
            launchTime: launchTime,
            now: now
        )
    }

    private func markCheckFinished() {
        defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
    }

    /// Checks quietly and updates the Settings/menu-bar badge without opening a card.
    private func autoCheck() {
        guard AppVariant.updatesEnabled else { return }
        guard !isChecking, card == nil, pendingChoiceReply == nil else { return }
        guard let updater else {
            logError("UpdateChecker: automatic check skipped; updater unavailable")
            return
        }
        guard updater.canCheckForUpdates else { return }
        isChecking = true
        manualCheckActive = false
        updater.checkForUpdateInformation()
    }

    /// Manually check for updates (user-triggered) and show the update card.
    func checkForUpdates() {
        guard AppVariant.updatesEnabled else { return }
        guard !isChecking else {
            focusCard()
            return
        }
        manualCheckActive = true
        isChecking = true
        informationOnlyUpdate = false
        presentCard(
            UpdateCardModel(
                phase: .checking,
                currentVersion: currentVersion,
                latestVersion: latestVersion
            )
        )
        guard let updater else {
            logError("UpdateChecker: manual check skipped; updater unavailable")
            manualCheckActive = false
            isChecking = false
            showCheckError()
            return
        }
        guard updater.canCheckForUpdates else {
            logError("UpdateChecker: manual check skipped; updater cannot check for updates")
            if card != nil {
                focusCard()
            } else {
                manualCheckActive = false
                isChecking = false
                showCheckError()
            }
            return
        }
        updater.checkForUpdates()
    }

    func closeCard() {
        clearCardState()
        closeCardWindow()
    }

    private func clearCardState() {
        let reply = pendingChoiceReply
        let acknowledgement = pendingAcknowledgement
        pendingChoiceReply = nil
        pendingAcknowledgement = nil
        manualCheckActive = false
        isChecking = false
        reply?(.dismiss)
        acknowledgement?()
        card = nil
    }

    func beginInstall() {
        guard let reply = pendingChoiceReply, let update = currentUpdate else { return }
        pendingChoiceReply = nil
        manualCheckActive = false
        isChecking = false
        if informationOnlyUpdate {
            reply(.dismiss)
            NSWorkspace.shared.open(update.releaseURL)
            card = nil
            closeCardWindow()
            return
        }
        card = UpdateCardModel(
            phase: .downloading(progress: 0),
            currentVersion: update.currentVersion,
            latestVersion: update.latestVersion,
            releaseURL: update.releaseURL
        )
        reply(.install)
    }

    func openChangelog() {
        let url = card?.releaseURL ?? currentUpdate?.releaseURL ?? AppLinks.releasePageURL
        NSWorkspace.shared.open(url)
    }

    private func focusCard() {
        cardWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showCheckError(_ error: Error? = nil) {
        presentCard(
            UpdateCardModel(
                phase: .error,
                currentVersion: currentVersion,
                latestVersion: latestVersion,
                title: "Couldn't check for updates",
                message: Self.errorMessage(for: error)
            )
        )
    }

    nonisolated static func errorMessage(for error: Error?) -> String {
        let feedUnavailable = "Update information isn't available yet."
        if let urlError = urlError(in: error),
           urlError.code == NSURLErrorBadServerResponse || urlError.code == NSURLErrorFileDoesNotExist {
            return feedUnavailable
        }
        let descriptions = errorDescriptions(in: error)
        if descriptions.contains(where: {
            $0.contains("(404)") || $0.localizedCaseInsensitiveContains("not found")
        }) {
            return feedUnavailable
        }
        if urlError(in: error) != nil {
            return "Check your internet connection and try again."
        }
        return "Couldn't check for updates. Try again later."
    }

    nonisolated private static func urlError(in error: Error?) -> NSError? {
        var current = error as NSError?
        for _ in 0..<6 {
            guard let next = current else { return nil }
            if next.domain == NSURLErrorDomain {
                return next
            }
            current = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    nonisolated private static func errorDescriptions(in error: Error?) -> [String] {
        var descriptions: [String] = []
        var current = error as NSError?
        for _ in 0..<6 {
            guard let next = current else { break }
            descriptions.append(next.localizedDescription)
            if let reason = next.userInfo[NSLocalizedFailureReasonErrorKey] as? String {
                descriptions.append(reason)
            }
            current = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return descriptions
    }

    nonisolated static func errorChainDescription(for error: Error) -> String {
        var parts: [String] = []
        var current: NSError? = error as NSError
        for _ in 0..<6 {
            guard let next = current else { break }
            var part = "\(next.domain) \(next.code): \(next.localizedDescription)"
            if let reason = next.userInfo[NSLocalizedFailureReasonErrorKey] as? String,
               !reason.isEmpty {
                part += " (\(reason))"
            }
            parts.append(part)
            current = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " -> ")
    }

    private func logError(_ message: String, error: Error? = nil) {
        if let error {
            os_log(
                "%{public}@: %{public}@",
                log: Self.log,
                type: .error,
                message,
                Self.errorChainDescription(for: error)
            )
        } else {
            os_log("%{public}@", log: Self.log, type: .error, message)
        }
    }

    private func showInstallError() {
        presentCard(
            UpdateCardModel(
                phase: .error,
                currentVersion: currentVersion,
                latestVersion: latestVersion,
                releaseURL: currentUpdate?.releaseURL,
                title: "Couldn't install the update",
                message: "Try again, or download the update from the releases page."
            )
        )
    }

    private func showUpdate(_ update: UpdateInfo) {
        currentUpdate = update
        latestVersion = update.latestVersion
        defaults.set(update.latestVersion, forKey: latestVersionKey)
        updateAvailability()
    }

    private func updateAvailability() {
        guard AppVariant.updatesEnabled, let latest = latestVersion else {
            isUpdateAvailable = false
            return
        }
        isUpdateAvailable = VersionComparator.isNewer(latest, than: currentVersion)
    }

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private func presentCard(_ model: UpdateCardModel) {
        card = model
        showCardWindow()
    }

    private func showCardWindow() {
        if cardWindow == nil {
            let panel = UpdateCardPanel(
                contentRect: NSRect(
                    x: 0,
                    y: 0,
                    width: UpdateCardLayout.width,
                    height: UpdateCardLayout.height
                ),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            panel.title = AppVariant.displayName
            panel.isOpaque = true
            panel.hasShadow = true
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.level = .floating
            panel.delegate = self
            panel.appearance = windowAppearance()
            let host = NSHostingController(
                rootView: AppRoot {
                    UpdateCardView(checker: self)
                        .frame(width: UpdateCardLayout.width, height: UpdateCardLayout.height)
                }
            )
            panel.contentViewController = host
            panel.setContentSize(NSSize(width: UpdateCardLayout.width, height: UpdateCardLayout.height))
            panel.contentMinSize = NSSize(width: UpdateCardLayout.width, height: UpdateCardLayout.height)
            panel.contentMaxSize = NSSize(width: UpdateCardLayout.width, height: UpdateCardLayout.height)
            cardWindow = panel
        }
        cardWindow?.center()
        focusCard()
    }

    private func windowAppearance() -> NSAppearance? {
        switch Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        case .dark:
            return NSAppearance(named: .darkAqua)
        case .light:
            return NSAppearance(named: .aqua)
        case .system:
            return nil
        }
    }

    private func closeCardWindow() {
        guard let window = cardWindow else { return }
        cardWindow = nil
        window.delegate = nil
        window.orderOut(nil)
        window.contentViewController = nil
    }
}

extension UpdateChecker: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        isChecking = true
        manualCheckActive = true
        presentCard(
            UpdateCardModel(
                phase: .checking,
                currentVersion: currentVersion,
                latestVersion: latestVersion
            )
        )
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        let version = appcastItem.displayVersionString.isEmpty
            ? appcastItem.versionString
            : appcastItem.displayVersionString
        let releaseURL = appcastItem.infoURL ?? AppLinks.releasePageURL
        let update = UpdateInfo(
            currentVersion: currentVersion,
            latestVersion: version,
            releaseURL: releaseURL
        )
        showUpdate(update)
        guard state.userInitiated else {
            reply(.dismiss)
            return
        }
        isChecking = false
        manualCheckActive = false
        informationOnlyUpdate = appcastItem.isInformationOnlyUpdate
        pendingChoiceReply = reply
        presentCard(
            UpdateCardModel(
                phase: .updateAvailable,
                currentVersion: currentVersion,
                latestVersion: version,
                releaseURL: releaseURL
            )
        )
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        guard manualCheckActive || card != nil else {
            acknowledgement()
            return
        }
        manualCheckActive = false
        isChecking = false
        latestVersion = currentVersion
        defaults.set(currentVersion, forKey: latestVersionKey)
        updateAvailability()
        pendingAcknowledgement = acknowledgement
        presentCard(
            UpdateCardModel(
                phase: .upToDate,
                currentVersion: currentVersion,
                latestVersion: currentVersion
            )
        )
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let installing = card.map { model in
            switch model.phase {
            case .downloading, .preparing, .installing:
                return true
            default:
                return false
            }
        } ?? false
        guard manualCheckActive || card != nil else {
            logError("UpdateChecker: quiet update check failed", error: error)
            acknowledgement()
            return
        }
        manualCheckActive = false
        isChecking = false
        pendingAcknowledgement = acknowledgement
        logError("UpdateChecker: updater error", error: error)
        if installing {
            showInstallError()
        } else {
            showCheckError(error)
        }
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        downloadExpected = 0
        downloadReceived = 0
        if let update = currentUpdate {
            card = UpdateCardModel(
                phase: .downloading(progress: 0),
                currentVersion: update.currentVersion,
                latestVersion: update.latestVersion,
                releaseURL: update.releaseURL
            )
        }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        downloadExpected = expectedContentLength
        updateDownloadProgress()
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        downloadReceived += length
        updateDownloadProgress()
    }

    private func updateDownloadProgress() {
        guard let update = currentUpdate else { return }
        let progress: Double? = downloadExpected > 0
            ? min(Double(downloadReceived) / Double(downloadExpected), 1.0)
            : nil
        if case .downloading(let oldProgress) = card?.phase {
            if let progress, let oldProgress {
                if progress < 1.0, abs(progress - oldProgress) < 0.005 {
                    return
                }
            } else if progress == nil, oldProgress == nil {
                return
            }
        }
        card = UpdateCardModel(
            phase: .downloading(progress: progress),
            currentVersion: update.currentVersion,
            latestVersion: update.latestVersion,
            releaseURL: update.releaseURL
        )
    }

    func showDownloadDidStartExtractingUpdate() {
        guard let update = currentUpdate else { return }
        card = UpdateCardModel(
            phase: .preparing(progress: 0),
            currentVersion: update.currentVersion,
            latestVersion: update.latestVersion,
            releaseURL: update.releaseURL
        )
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        guard let update = currentUpdate else { return }
        card = UpdateCardModel(
            phase: .preparing(progress: min(max(progress, 0), 1)),
            currentVersion: update.currentVersion,
            latestVersion: update.latestVersion,
            releaseURL: update.releaseURL
        )
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let update = currentUpdate {
            card = UpdateCardModel(
                phase: .installing,
                currentVersion: update.currentVersion,
                latestVersion: update.latestVersion,
                releaseURL: update.releaseURL
            )
        }
        reply(.install)
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        if let update = currentUpdate {
            card = UpdateCardModel(
                phase: .installing,
                currentVersion: update.currentVersion,
                latestVersion: update.latestVersion,
                releaseURL: update.releaseURL
            )
        }
    }

    func showUpdateInstalledAndRelaunched(
        _ relaunched: Bool,
        acknowledgement: @escaping () -> Void
    ) {
        acknowledgement()
        if relaunched {
            card = nil
            closeCardWindow()
        } else if let update = currentUpdate {
            presentCard(
                UpdateCardModel(
                    phase: .installed,
                    currentVersion: update.latestVersion,
                    latestVersion: update.latestVersion,
                    releaseURL: update.releaseURL,
                    title: "Update installed",
                    message: "Restart \(AppVariant.displayName) to use the new version."
                )
            )
        }
    }

    func dismissUpdateInstallation() {
        pendingChoiceReply = nil
        pendingAcknowledgement = nil
        manualCheckActive = false
        isChecking = false
        if card != nil {
            card = nil
            closeCardWindow()
        }
    }

    func showUpdateInFocus() {
        focusCard()
    }
}

extension UpdateChecker: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString.isEmpty
            ? item.versionString
            : item.displayVersionString
        latestVersion = version
        defaults.set(version, forKey: latestVersionKey)
        updateAvailability()
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        if card == nil {
            latestVersion = currentVersion
            defaults.set(currentVersion, forKey: latestVersionKey)
            updateAvailability()
        }
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: Error?
    ) {
        markCheckFinished()
        if !manualCheckActive {
            isChecking = false
        }
        if manualCheckActive, card?.phase == .checking {
            manualCheckActive = false
            isChecking = false
            if let error {
                showCheckError(error)
            }
        }
        if let error {
            logError("UpdateChecker: update cycle finished with error", error: error)
        }
    }
}

extension UpdateChecker: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === cardWindow else { return }
        cardWindow = nil
        clearCardState()
    }
}

private final class UpdateCardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
