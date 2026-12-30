import Foundation
import SwiftUI

enum StatusTone {
    case success
    case neutral
}

/// Shared page container: 24 pt padding, 640 pt maximum content width, centered.
/// Content sits inside a ScrollView so no page can raise the window's minimum height.
struct PageLayout<Content: View>: View {
    let subtitle: String?
    let centersContent: Bool
    private let content: Content
    @Environment(\.palette) private var palette

    init(
        subtitle: String? = nil,
        centersContent: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.subtitle = subtitle
        self.centersContent = centersContent
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let subtitle {
                        Text(subtitle)
                            .font(.mirroringBody)
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    content
                        .frame(
                            maxWidth: .infinity,
                            minHeight: contentMinHeight(for: proxy.size.height),
                            alignment: centersContent ? .center : .top
                        )
                }
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(Tokens.screenPadding)
            }
            .background(palette.background)
        }
        .background(palette.background)
    }

    private func contentMinHeight(for height: CGFloat) -> CGFloat {
        guard centersContent else { return 0 }
        let available = height - Tokens.screenPadding * 2
        let subtitleBlock: CGFloat = subtitle == nil ? 0 : 48
        return max(0, available - subtitleBlock)
    }
}

struct StateMessageView: View {
    let systemImage: String
    let title: String
    let message: String
    var iconColor: Color? = nil
    var primaryTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
    var footnote: String? = nil
    var phase: String? = nil
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(palette.surfaceRaised)
                    .frame(width: 96, height: 96)
                Image(systemName: systemImage)
                    .font(.system(size: 48, weight: .regular))
                    .foregroundStyle(iconColor ?? palette.accent)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.mirroringTitle)
                .foregroundStyle(palette.text)
                .multilineTextAlignment(.center)
                .padding(.top, 20)
            Text(message)
                .font(.mirroringBody)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if let primaryTitle, let primaryAction {
                PrimaryButton(title: primaryTitle, action: primaryAction, phase: phase)
                    .padding(.top, 24)
            }
            if let footnote {
                Text(footnote)
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: 360)
    }
}

struct LoadingStateView: View {
    let title: String
    let message: String
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.large)
                .tint(palette.accent)
                .accessibilityLabel("Loading")
            Text(title)
                .font(.mirroringTitle)
                .foregroundStyle(palette.text)
                .multilineTextAlignment(.center)
                .padding(.top, 20)
            Text(message)
                .font(.mirroringBody)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
        .frame(maxWidth: 360)
    }
}

struct StatusBadgeView: View {
    let label: String
    var tone: StatusTone = .success
    @Environment(\.palette) private var palette

    var body: some View {
        let tint = tone == .success ? palette.success : palette.textSecondary
        let textColor = tone == .success ? palette.successText : palette.textSecondary
        HStack(spacing: 4) {
            Image(systemName: tone == .success ? "checkmark.circle.fill" : "info.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .accessibilityHidden(true)
            Text(label)
                .font(.mirroringCaption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            tint.opacity(0.16),
            in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
        )
    }
}

struct SurfaceCard<Content: View>: View {
    @Environment(\.palette) private var palette
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(Tokens.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.surface,
                in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
                    .strokeBorder(palette.outline, lineWidth: 1)
            )
    }
}

struct DeviceCardView: View {
    let name: String
    let meta: String
    let statusLabel: String
    let statusTone: StatusTone
    let actionTitle: String?
    let action: () -> Void
    var phase: String? = nil
    var transports: [String] = []
    @Environment(\.palette) private var palette

    private var inlineTransports: [String] {
        transports.filter { $0 != "USB" }
    }

    private var stackedTransports: [String] {
        transports.filter { $0 == "USB" }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(palette.surfaceRaised)
                    .frame(width: 44, height: 44)
                Image(systemName: "iphone")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(name)
                    .font(.mirroringHeadline)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Text(meta)
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        StatusBadgeView(label: statusLabel, tone: statusTone)
                        ForEach(inlineTransports, id: \.self) { transport in
                            StatusBadgeView(label: transport, tone: .success)
                        }
                    }
                    ForEach(stackedTransports, id: \.self) { transport in
                        StatusBadgeView(label: transport, tone: .success)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 8)
            if let actionTitle {
                SecondaryButton(
                    title: actionTitle,
                    expandsHorizontally: false,
                    action: action,
                    phase: phase
                )
            }
        }
        .padding(Tokens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            palette.surface,
            in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
                .strokeBorder(palette.outline, lineWidth: 1)
        )
    }
}

struct DebugOverlayView: View {
    let stats: DebugStats

    var body: some View {
        HStack(spacing: 16) {
            metric(label: "FPS", value: "\(stats.fps)")
            metric(label: "Bitrate", value: String(format: "%.1f Mbps", stats.bitrateMbps))
            metric(label: "RTT", value: "\(stats.rttMs) ms")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Color(hex: 0x0B0D12).opacity(0.72),
            in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private func metric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.mirroringCaption)
                .foregroundStyle(Color(hex: 0x9AA3B2))
            Text(value)
                .font(.mirroringCaption.weight(.semibold))
                .foregroundStyle(Color(hex: 0xE8EBF2))
        }
    }
}

struct VideoSurfaceView: View {
    let aspectRatio: CGFloat
    var label: String? = nil
    var stats: DebugStats? = nil
    var cornerRadius: CGFloat = Tokens.radius
    var showsBorder: Bool = true
    @Environment(\.palette) private var palette

    var body: some View {
        Rectangle()
            .fill(Color.black)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                if let label {
                    Text(label)
                        .font(.mirroringCaption)
                        .foregroundStyle(Color(hex: 0xE8EBF2))
                        .padding(12)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let stats {
                    DebugOverlayView(stats: stats)
                        .padding(12)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if showsBorder {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(palette.outline, lineWidth: 1)
                }
            }
    }
}

struct PhaseNoticeView: View {
    let text: String
    @Environment(\.palette) private var palette

    var body: some View {
        Text(text)
            .font(.mirroringCaption)
            .foregroundStyle(palette.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
    }
}
