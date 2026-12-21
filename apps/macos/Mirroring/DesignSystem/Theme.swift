import SwiftUI

extension Font {
    static let mirroringDisplay = Font.system(size: 28, weight: .semibold)
    static let mirroringTitle = Font.system(size: 22, weight: .semibold)
    static let mirroringHeadline = Font.system(size: 17, weight: .semibold)
    static let mirroringBody = Font.system(size: 15, weight: .regular)
    static let mirroringLabel = Font.system(size: 15, weight: .medium)
    static let mirroringCaption = Font.system(size: 12, weight: .regular)
}

struct PrimaryButton: View {
    let title: String
    var expandsHorizontally: Bool = true
    let action: () -> Void
    var phase: String? = nil
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .center, spacing: 0) {
            Button(action: action) {
                Text(title)
                    .font(.mirroringLabel)
                    .multilineTextAlignment(.center)
                    .frame(
                        maxWidth: expandsHorizontally ? .infinity : nil,
                        minHeight: Tokens.buttonMinHeight
                    )
                    .padding(.horizontal, expandsHorizontally ? 24 : 16)
            }
            .buttonStyle(MirroringPrimaryButtonStyle(palette: palette))
            .disabled(phase != nil)
            .opacity(phase == nil ? 1.0 : 0.5)
            if let phase {
                PhaseNoticeView(text: "Available in \(phase)")
            }
        }
        .frame(maxWidth: expandsHorizontally ? .infinity : nil)
    }
}

private struct MirroringPrimaryButtonStyle: ButtonStyle {
    let palette: Palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.onAccent)
            .background(
                palette.accent.opacity(configuration.isPressed ? 0.82 : 1.0),
                in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous))
    }
}

struct SecondaryButton: View {
    let title: String
    var expandsHorizontally: Bool = true
    let action: () -> Void
    var phase: String? = nil
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .center, spacing: 0) {
            Button(action: action) {
                Text(title)
                    .font(.mirroringLabel)
                    .multilineTextAlignment(.center)
                    .frame(
                        maxWidth: expandsHorizontally ? .infinity : nil,
                        minHeight: Tokens.touchTarget
                    )
                    .padding(.horizontal, expandsHorizontally ? 24 : 12)
            }
            .buttonStyle(MirroringSecondaryButtonStyle(palette: palette))
            .disabled(phase != nil)
            .opacity(phase == nil ? 1.0 : 0.5)
            if let phase {
                PhaseNoticeView(text: "Available in \(phase)")
            }
        }
        .frame(maxWidth: expandsHorizontally ? .infinity : nil)
    }
}

private struct MirroringSecondaryButtonStyle: ButtonStyle {
    let palette: Palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.text)
            .background(
                (configuration.isPressed ? palette.surfaceRaised : Color.clear),
                in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
                    .strokeBorder(palette.outline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous))
    }
}

/// Design-time host for previews: applies the palette and a fixed window size.
struct PreviewHost<Content: View>: View {
    let dark: Bool
    let width: CGFloat
    let height: CGFloat
    private let content: Content

    init(
        dark: Bool = true,
        width: CGFloat = 760,
        height: CGFloat = 560,
        @ViewBuilder content: () -> Content
    ) {
        self.dark = dark
        self.width = width
        self.height = height
        self.content = content()
    }

    var body: some View {
        let palette = dark ? Tokens.dark : Tokens.light
        content
            .frame(width: width, height: height)
            .background(palette.background)
            .environment(\.palette, palette)
            .preferredColorScheme(dark ? .dark : .light)
    }
}
