import SwiftUI

struct ResolutionsView: View {
    @EnvironmentObject private var sessionHandler: MirroringSessionHandler
    @Environment(\.palette) private var palette

    var body: some View {
        Form {
            Section("Resolution") {
                Picker("Max edge", selection: Binding(
                    get: { sessionHandler.preferredMaxEdge },
                    set: { value in
                        sessionHandler.preferredMaxEdge = value
                        sessionHandler.sendControl(
                            maxEdge: value,
                            bitrateMbps: sessionHandler.preferredBitrateMbps
                        )
                    }
                )) {
                    Text("Native").tag(0)
                    Text("480p").tag(480)
                    Text("720p").tag(720)
                    Text("900p").tag(900)
                    Text("1080p").tag(1080)
                    Text("2K").tag(2560)
                    Text("4K").tag(3840)
                }
                .pickerStyle(.segmented)

                Text("Applies immediately to an active mirroring session and keeps the phone's aspect ratio.")
                    .font(.mirroringCaption)
                    .foregroundStyle(palette.textSecondary)
            }

            Section("Bitrate") {
                Picker("Target bitrate", selection: Binding(
                    get: { sessionHandler.preferredBitrateMbps },
                    set: { value in
                        sessionHandler.preferredBitrateMbps = value
                        sessionHandler.sendControl(
                            maxEdge: sessionHandler.preferredMaxEdge,
                            bitrateMbps: value
                        )
                    }
                )) {
                    Text("6M").tag(6)
                    Text("8M").tag(8)
                    Text("12M").tag(12)
                    Text("16M").tag(16)
                }
                .pickerStyle(.segmented)

                Text("Higher bitrates improve sharpness on fast motion over Wi-Fi.")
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
    }
}
