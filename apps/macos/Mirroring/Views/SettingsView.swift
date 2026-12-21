import AppKit
import SwiftUI

struct SettingsView: View {
    @AppStorage("appearance") private var appearanceRaw = Appearance.system.rawValue
    @State private var screenRecordingAllowed = CGPreflightScreenCaptureAccess()
    @Environment(\.palette) private var palette

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }

    private var appBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
    }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearanceRaw) {
                    ForEach(Appearance.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Permissions") {
                HStack(spacing: 12) {
                    Label(
                        screenRecordingAllowed ? "Allowed" : "Off",
                        systemImage: screenRecordingAllowed ? "checkmark.circle.fill" : "xmark.circle"
                    )
                    .foregroundStyle(screenRecordingAllowed ? palette.successText : palette.errorText)
                    Spacer(minLength: 8)
                    Button("Open Settings") {
                        PrivacySettings.openScreenRecording()
                    }
                }
                LabeledContent("Local Network") {
                    Text("Asked when discovery starts")
                        .foregroundStyle(palette.textSecondary)
                }
                Text("macOS asks for Screen Recording access when sharing starts, and Local Network access the first time Mirroring looks for a phone.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }

            Section("Paired devices") {
                LabeledContent("Paired phones") {
                    Text("None")
                        .foregroundStyle(palette.textSecondary)
                }
                Text("Phones you pair with a QR code will appear here.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }

            Section("About") {
                LabeledContent("Version", value: "\(appVersion) (\(appBuild))")
                Text("LAN only. No accounts, no cloud, no internet relay.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .tint(palette.accent)
        .frame(maxWidth: 640, maxHeight: .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Tokens.screenPadding)
        .background(palette.background)
        .onAppear {
            screenRecordingAllowed = CGPreflightScreenCaptureAccess()
        }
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
