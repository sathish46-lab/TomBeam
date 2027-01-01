import AppKit
import SwiftUI

enum UpdateCardLayout {
    static let width: CGFloat = 340
    static let height: CGFloat = 190
}

struct UpdateCardView: View {
    @ObservedObject var checker: UpdateChecker
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            palette.surface
            if let card = checker.card {
                content(for: card)
            }
        }
        .frame(width: UpdateCardLayout.width, height: UpdateCardLayout.height)
        .onExitCommand {
            if checker.card?.allowsClose == true {
                checker.closeCard()
            }
        }
    }

    @ViewBuilder
    private func content(for card: UpdateCardModel) -> some View {
        VStack(spacing: 0) {
            header(for: card)
            Spacer().frame(height: 10)
            detail(for: card)
            Spacer(minLength: 8)
            actions(for: card)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(for card: UpdateCardModel) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            Text(title(for: card))
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(palette.text)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func title(for card: UpdateCardModel) -> String {
        if let title = card.title {
            return title
        }
        switch card.phase {
        case .checking:
            return "Checking for updates…"
        case .updateAvailable:
            return "New version available"
        case .upToDate:
            return "You're up to date"
        case .error:
            return "Couldn't check for updates"
        case .downloading:
            return "Downloading update"
        case .preparing:
            return "Preparing update…"
        case .installing:
            return "Installing update…"
        case .installed:
            return "Update installed"
        }
    }

    @ViewBuilder
    private func detail(for card: UpdateCardModel) -> some View {
        switch card.phase {
        case .checking:
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.accent)
                Text("Current version: \(displayVersion(card.currentVersion))")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity)
        case .updateAvailable:
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                GridRow {
                    versionText("Current version:")
                    versionText(displayVersion(card.currentVersion))
                }
                if let latest = card.latestVersion {
                    GridRow {
                        versionText("Latest version:")
                        versionText(displayVersion(latest))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        case .upToDate:
            VStack(spacing: 6) {
                Text("\(AppVariant.displayName) is up to date.")
                    .font(.mirroringBody)
                    .foregroundStyle(palette.text)
                Text("Current version: \(displayVersion(card.currentVersion))")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity)
        case .error:
            Text(card.message ?? "Check your internet connection and try again.")
                .font(.mirroringBody)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        case .downloading(let progress):
            progressDetail(label: progressLabel(prefix: "Downloading", progress: progress), progress: progress)
        case .preparing(let progress):
            progressDetail(label: progressLabel(prefix: "Preparing", progress: progress), progress: progress)
        case .installing:
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.accent)
                Text("\(AppVariant.displayName) will relaunch when the update is complete.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        case .installed:
            Text(card.message ?? "Restart \(AppVariant.displayName) to use the new version.")
                .font(.mirroringBody)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
    }

    private func versionText(_ value: String) -> some View {
        Text(value)
            .font(.mirroringBody.weight(.semibold))
            .foregroundStyle(palette.text)
    }

    private func displayVersion(_ value: String) -> String {
        if value.hasPrefix("v") || value.hasPrefix("V") {
            return "v" + value.dropFirst()
        }
        return "v\(value)"
    }

    private func progressDetail(label: String, progress: Double?) -> some View {
        VStack(spacing: 8) {
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(palette.accent)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(palette.accent)
            }
            Text(label)
                .font(.mirroringCaption)
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func progressLabel(prefix: String, progress: Double?) -> String {
        guard let progress else { return "\(prefix)…" }
        let percent = Int((min(max(progress, 0), 1) * 100).rounded())
        return "\(prefix) \(percent)%"
    }

    @ViewBuilder
    private func actions(for card: UpdateCardModel) -> some View {
        switch card.phase {
        case .updateAvailable:
            HStack(spacing: 10) {
                CardButton(title: "Close") {
                    checker.closeCard()
                }
                CardButton(title: "Changelog") {
                    checker.openChangelog()
                }
                CardButton(title: "Download") {
                    checker.beginInstall()
                }
            }
        case .upToDate, .installed, .error:
            CardButton(title: "Close") {
                checker.closeCard()
            }
        case .checking, .downloading, .preparing, .installing:
            EmptyView()
        }
    }
}

private struct CardButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.mirroringLabel)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(UpdateCardButtonStyle(palette: palette))
    }
}

private struct UpdateCardButtonStyle: ButtonStyle {
    let palette: Palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.text)
            .background(
                palette.text.opacity(configuration.isPressed ? 0.20 : 0.12),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
