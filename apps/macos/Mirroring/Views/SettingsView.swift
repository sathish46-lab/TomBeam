import SwiftUI

struct SettingsView: View {
    @AppStorage("appearance") private var appearanceRaw = Appearance.system.rawValue
    @Environment(\.palette) private var palette

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }

    private var appBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Appearance")
                        .font(.mirroringHeadline)
                        .foregroundStyle(palette.text)
                    AppearancePicker(selection: $appearanceRaw)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("About")
                        .font(.mirroringHeadline)
                        .foregroundStyle(palette.text)
                    SurfaceCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Mirroring")
                                .font(.mirroringHeadline)
                                .foregroundStyle(palette.text)
                            Text("Version \(appVersion) (\(appBuild))")
                                .font(.mirroringBody)
                                .foregroundStyle(palette.textSecondary)
                            Text("LAN only. No accounts, no cloud, no internet relay.")
                                .font(.mirroringBody)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
            }
            .padding(Tokens.screenPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.background)
    }
}

private struct AppearancePicker: View {
    @Binding var selection: String
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Appearance.allCases) { option in
                let selected = selection == option.rawValue
                Button {
                    selection = option.rawValue
                } label: {
                    Text(option.title)
                        .font(.mirroringLabel)
                        .foregroundStyle(selected ? palette.onAccent : palette.text)
                        .frame(maxWidth: .infinity, minHeight: Tokens.touchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(selected ? palette.accent : Color.clear)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .background(
            palette.surface,
            in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
                .strokeBorder(palette.outline, lineWidth: 1)
        )
    }
}

#Preview("Settings · Dark") {
    PreviewHost(width: 640, height: 600) {
        SettingsView()
    }
}

#Preview("Settings · Light") {
    PreviewHost(dark: false, width: 640, height: 600) {
        SettingsView()
    }
}
