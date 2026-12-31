import AppKit
import SwiftUI

enum PrivacySettings {
    static func openScreenRecording() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system:
            return "System"
        case .dark:
            return "Dark"
        case .light:
            return "Light"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .dark:
            return .dark
        case .light:
            return .light
        }
    }
}

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case devices
    case resolutions
    case pair
    case mirroring
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .devices:
            return "Devices"
        case .resolutions:
            return "Resolutions"
        case .pair:
            return "Pair"
        case .mirroring:
            return "Mirroring"
        case .settings:
            return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .devices:
            return "desktopcomputer"
        case .resolutions:
            return "aspectratio"
        case .pair:
            return "qrcode"
        case .mirroring:
            return "play.rectangle"
        case .settings:
            return "gearshape"
        }
    }
}

/// Single source of truth for external links. The app only hands these URLs
/// to the system browser; it never connects to them itself.
enum AppLinks {
    static let repo = "sathish46-lab/TomBeam"
    static let privacyPolicyURL = URL(string: "https://tombeam.tomweb.in/privacy")!
    static let releasePageURL = URL(string: "https://github.com/\(repo)/releases/latest")!
    static let bugReportURL = URL(string: "https://github.com/\(repo)/issues/new?template=bug_report.yml")!
}

/// Holds main-window navigation so the menu bar can open Pair/Settings even
/// when the main window is closed.
final class AppNavigationRouter: ObservableObject {
    @Published var selection: SidebarItem? = .devices
}

/// Applies the persisted appearance setting and resolves the active palette.
struct AppRoot<Content: View>: View {
    @AppStorage("appearance") private var appearanceRaw = Appearance.system.rawValue
    @Environment(\.colorScheme) private var systemScheme
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        let appearance = Appearance(rawValue: appearanceRaw) ?? .system
        let scheme = appearance.colorScheme ?? systemScheme
        let palette = scheme == .dark ? Tokens.dark : Tokens.light
        content()
            .environment(\.palette, palette)
            .preferredColorScheme(appearance.colorScheme)
    }
}
