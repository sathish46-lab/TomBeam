import Foundation
import os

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

/// Checks GitHub Releases for a newer version of the app.
///
/// The check frequency is chosen by the user in Settings. Fails silently when offline.
final class UpdateChecker: ObservableObject {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "UpdateChecker")
    private static let dayInterval: TimeInterval = 24 * 60 * 60

    /// Owner/repo taken from `git remote get-url origin`.
    private static let repo = "sathish46-lab/TomBeam"
    private static let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    @Published private(set) var latestVersion: String? = nil
    @Published private(set) var isUpdateAvailable = false
    @Published private(set) var isChecking = false
    @Published var frequency: UpdateCheckFrequency {
        didSet {
            guard frequency != oldValue else { return }
            defaults.set(frequency.rawValue, forKey: frequencyKey)
            if shouldAutoCheck() {
                checkForUpdates()
            }
        }
    }

    var showsUpdateInMenuBar: Bool {
        isUpdateAvailable && frequency != .silent && frequency != .never
    }

    private let defaults = UserDefaults.standard
    private let lastCheckKey = "updateCheckerLastCheck"
    private let latestVersionKey = "updateCheckerLatestVersion"
    private let frequencyKey = "updateCheckerFrequency"
    private let launchTime = Date()

    init() {
        let savedFrequency = UserDefaults.standard.string(forKey: "updateCheckerFrequency")
        frequency = UpdateCheckFrequency(rawValue: savedFrequency ?? "") ?? .daily
        if let saved = defaults.string(forKey: latestVersionKey) {
            latestVersion = saved
        }
        updateAvailability()
        if shouldAutoCheck() {
            checkForUpdates()
        }
    }

    private func shouldAutoCheck(now: Date = Date()) -> Bool {
        let lastCheck = defaults.double(forKey: lastCheckKey)
        let lastDate = lastCheck > 0 ? Date(timeIntervalSince1970: lastCheck) : nil

        switch frequency {
        case .never:
            return false
        case .atLaunch:
            guard let lastDate else { return true }
            return lastDate < launchTime
        case .daily, .silent:
            return intervalElapsed(lastDate, interval: Self.dayInterval, now: now)
        case .weekly:
            return intervalElapsed(lastDate, interval: 7 * Self.dayInterval, now: now)
        case .monthly:
            return intervalElapsed(lastDate, interval: 30 * Self.dayInterval, now: now)
        }
    }

    private func intervalElapsed(_ lastDate: Date?, interval: TimeInterval, now: Date) -> Bool {
        guard let lastDate else { return true }
        return now.timeIntervalSince(lastDate) >= interval
    }

    /// Manually check for updates (user-triggered).
    func checkForUpdates() {
        guard !isChecking else { return }
        isChecking = true

        var request = URLRequest(url: Self.apiURL)
        request.setValue("TomBeam/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            guard let self else { return }
            var version: String?
            if let data, error == nil,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let tagName = json["tag_name"] as? String {
                let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
                version = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
            } else {
                os_log("UpdateChecker: update check failed: %{public}@",
                       log: Self.log, type: .error, error?.localizedDescription ?? "invalid response")
            }
            DispatchQueue.main.async {
                self.isChecking = false
                self.defaults.set(Date().timeIntervalSince1970, forKey: self.lastCheckKey)
                if let version, !version.isEmpty {
                    self.latestVersion = version
                    self.defaults.set(version, forKey: self.latestVersionKey)
                }
                self.updateAvailability()
            }
        }.resume()
    }

    private func updateAvailability() {
        guard let latest = latestVersion else {
            isUpdateAvailable = false
            return
        }
        isUpdateAvailable = VersionComparator.isNewer(latest, than: currentVersion)
    }

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}
