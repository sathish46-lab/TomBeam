import AppKit
import SwiftUI

struct SettingsView: View {
    @AppStorage("appearance") private var appearanceRaw = Appearance.system.rawValue
    @State private var screenRecordingAllowed = CGPreflightScreenCaptureAccess()
    @AppStorage("clipboard_send_enabled") private var clipboardSendEnabled = false
    @AppStorage("clipboard_receive_enabled") private var clipboardReceiveEnabled = false
    @State private var resetIdentityAlert = false
    @EnvironmentObject private var pairingViewModel: PairingViewModel
    @EnvironmentObject private var updateChecker: UpdateChecker
    @Environment(MirroringSessionHandler.self) private var sessionHandler
    @Environment(\.palette) private var palette

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }

    private var appBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
    }

    private var clipboardStatusText: String {
        switch sessionHandler.clipboardStatus {
        case .off: return "Off"
        case .ready: return "On"
        case .notConnected: return "Not connected"
        case .permissionDenied: return "Clipboard access blocked"
        case .permissionAsk: return "Clipboard access needs approval"
        }
    }

    private var clipboardStatusColor: Color {
        switch sessionHandler.clipboardStatus {
        case .ready: return palette.successText
        case .permissionDenied: return palette.errorText
        case .off, .notConnected, .permissionAsk: return palette.textSecondary
        }
    }

    private var clipboardGuidance: String? {
        switch sessionHandler.clipboardStatus {
        case .notConnected:
            return "Open \(AppVariant.displayName) on your phone to reconnect."
        case .permissionDenied:
            return "macOS is blocking clipboard reads for \(AppVariant.displayName). In System Settings, open Privacy & Security → Pasteboard and allow \(AppVariant.displayName)."
        case .permissionAsk:
            return "macOS will ask before \(AppVariant.displayName) can read the clipboard. Choose Always Allow so clipboard sync can keep working."
        case .off, .ready:
            return nil
        }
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
                    Text("Screen Recording")
                        .foregroundStyle(palette.textSecondary)
                    Text(screenRecordingAllowed ? "Allowed" : "Off")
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
                Text("macOS asks for Screen Recording access when sharing starts, and Local Network access the first time \(AppVariant.displayName) looks for a phone.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }

            Section("Clipboard sync") {
                Toggle("Send clipboard from Mac to phone", isOn: $clipboardSendEnabled)
                    .onChange(of: clipboardSendEnabled) { _, newValue in
                        sessionHandler.setClipboardSendEnabled(newValue)
                    }
                Toggle("Receive clipboard from phone on Mac", isOn: $clipboardReceiveEnabled)
                    .onChange(of: clipboardReceiveEnabled) { _, newValue in
                        sessionHandler.setClipboardReceiveEnabled(newValue)
                    }
                LabeledContent("Status") {
                    Text(clipboardStatusText)
                        .foregroundStyle(clipboardStatusColor)
                }
                if let guidance = clipboardGuidance {
                    Text(guidance)
                        .font(.mirroringCaption)
                        .foregroundStyle(palette.textSecondary)
                }
                Text("Both switches start off. Only turn on the direction you need. Sensitive and concealed content is skipped. Keep the \(AppVariant.displayName) app open on both devices.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }

            Section("Identity") {
                LabeledContent("Fingerprint") {
                    Text(CertificateStore.fingerprintHex)
                        .font(.mirroringCaption)
                        .foregroundStyle(palette.textSecondary)
                        .textSelection(.enabled)
                }
                Button("Reset identity") {
                    resetIdentityAlert = true
                }
                .foregroundStyle(palette.errorText)
                .buttonStyle(.plain)
                .font(.mirroringCaption)
                .alert("Reset identity?", isPresented: $resetIdentityAlert) {
                    Button("Reset", role: .destructive) {
                        CertificateStore.resetIdentity()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This deletes the Mac's identity from the Keychain. Restart the app to generate a new one. You will need to re-pair with your phone.")
                }
                Text("Restart the app after resetting to generate a new identity.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }

            Section("Paired devices") {
                if pairingViewModel.pairedDevices.isEmpty {
                    LabeledContent("Paired phones") {
                        Text("None")
                            .foregroundStyle(palette.textSecondary)
                    }
                    Text("Phones you pair with a QR code will appear here.")
                        .font(.mirroringCaption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    PairedDevicesList(
                        devices: pairingViewModel.pairedDevices,
                        onUnpair: pairingViewModel.unpair(deviceId:)
                    )
                }
            }

            if AppVariant.updatesEnabled {
                Section("Updates") {
                    Picker("Check for updates", selection: $updateChecker.frequency) {
                        ForEach(UpdateCheckFrequency.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.menu)

                    Text(updateChecker.frequency.detail)
                        .font(.mirroringCaption)
                        .foregroundStyle(palette.textSecondary)

                    if updateChecker.isUpdateAvailable, let latest = updateChecker.latestVersion {
                        LabeledContent("Update available", value: latest)
                    }

                    Button(updateChecker.isChecking ? "Checking…" : "Check for updates") {
                        updateChecker.checkForUpdates()
                    }
                    .buttonStyle(.plain)
                    .font(.mirroringCaption)
                    .disabled(updateChecker.isChecking)
                }
            }

            Section("About") {
                LabeledContent("Version", value: "\(appVersion) (\(appBuild))")
                Text(AppVariant.updatesEnabled
                     ? "LAN only. No accounts or cloud. Update checks use GitHub."
                     : "LAN only. No accounts or cloud. Development build.")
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
            sessionHandler.refreshClipboardStatus()
        }
    }
}

struct PairedDevicesList: View {
    let devices: [DeviceSummary]
    let onUnpair: (String) -> Void

    var body: some View {
        ForEach(devices, id: \.id) { device in
            PairedDeviceRow(device: device, onForget: onUnpair)
        }
    }
}

struct PairedDeviceRow: View {
    let device: DeviceSummary
    let onForget: (String) -> Void
    @Environment(\.palette) private var palette

    private var subtitle: String {
        String(device.id.prefix(8)) + "…"
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.mirroringBody)
                    .foregroundStyle(palette.text)
                Text(subtitle)
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }
            Spacer(minLength: 8)
            Button("Forget") { onForget(device.id) }
                .buttonStyle(.plain)
                .font(.mirroringCaption)
                .foregroundStyle(palette.errorText)
        }
        .padding(.vertical, 4)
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
