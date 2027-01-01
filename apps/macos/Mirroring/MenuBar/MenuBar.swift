import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Pure status derivation shared by the menu bar and any future status UI.
/// Keeps the menu bar free of session/transport logic and unit-testable.
struct MenuBarStatusModel {
    struct Status: Equatable {
        let title: String
        let subtitle: String?
        let statsLine: String?
        let clipboardLine: String?
        let canShowVideoWindow: Bool
        let canStop: Bool
        let iconName: String
    }

    static func status(
        receiverState: MirroringSessionHandler.ReceiverState,
        pairedDevices: [DeviceSummary],
        wifiDeviceIds: Set<String>,
        usbDevices: [USBDeviceManager.USBDevice],
        stats: DebugStats?,
        videoSize: CGSize,
        clipboardSendEnabled: Bool,
        clipboardReceiveEnabled: Bool,
        identityChangedDeviceIds: Set<String> = []
    ) -> Status {
        let connectedTransports = pairedDevices
            .compactMap { device -> (DeviceSummary, [String])? in
                let transports = transports(for: device, wifiDeviceIds: wifiDeviceIds, usbDevices: usbDevices)
                return transports.isEmpty ? nil : (device, transports)
            }
        let firstConnected = connectedTransports.first
        let peerName = firstConnected?.0.name ?? pairedDevices.first?.name ?? "Android phone"
        let primaryTransports = firstConnected?.1 ?? []

        let title: String
        let subtitle: String?
        switch receiverState {
        case .receiving:
            title = primaryTransports.isEmpty
                ? "Receiving from \(peerName)"
                : "Receiving from \(peerName) · \(primaryTransports.joined(separator: " / "))"
            subtitle = nil
        case .connecting:
            title = "Connecting to \(peerName)…"
            subtitle = nil
        case .lost:
            title = "Connection lost with \(peerName)"
            subtitle = nil
        case .idle:
            if pairedDevices.isEmpty {
                title = "No paired devices"
                subtitle = nil
            } else if let changed = pairedDevices.first(where: { identityChangedDeviceIds.contains($0.id) }) {
                title = "\(changed.name) — Identity changed, pair again"
                subtitle = nil
            } else if !primaryTransports.isEmpty {
                title = "\(peerName) — Connected"
                subtitle = primaryTransports.joined(separator: " / ")
            } else {
                title = "\(pairedDevices.first!.name) — Paired · Offline"
                subtitle = nil
            }
        }

        let statsLine: String?
        if receiverState == .receiving, let stats, stats.fps > 0 || stats.bitrateMbps > 0 || stats.rttMs > 0 {
            var parts: [String] = []
            if videoSize.width > 0 && videoSize.height > 0 {
                parts.append("\(Int(videoSize.width))×\(Int(videoSize.height))")
            }
            parts.append("\(stats.fps) fps")
            parts.append(String(format: "%.1f Mbps", stats.bitrateMbps))
            parts.append("\(stats.rttMs) ms")
            statsLine = parts.joined(separator: " · ")
        } else {
            statsLine = nil
        }

        let clipboardLine: String?
        if clipboardSendEnabled || clipboardReceiveEnabled {
            clipboardLine = "Clipboard: \(clipboardSendEnabled ? "Send on" : "Send off") · \(clipboardReceiveEnabled ? "Receive on" : "Receive off")"
        } else {
            clipboardLine = nil
        }

        return Status(
            title: title,
            subtitle: subtitle,
            statsLine: statsLine,
            clipboardLine: clipboardLine,
            canShowVideoWindow: receiverState != .idle,
            canStop: receiverState == .connecting || receiverState == .receiving,
            iconName: (receiverState == .receiving || receiverState == .connecting) ? "play.rectangle.fill" : "rectangle.on.rectangle"
        )
    }

    private static func transports(
        for device: DeviceSummary,
        wifiDeviceIds: Set<String>,
        usbDevices: [USBDeviceManager.USBDevice]
    ) -> [String] {
        var result: [String] = []
        if wifiDeviceIds.contains(device.id.lowercased()) {
            result.append("Wi-Fi")
        }
        if usbDevices.contains(where: {
            $0.state == .device && USBDeviceManager.isSameDevice(usbModel: $0.model, pairedName: device.name)
        }) {
            result.append("USB")
        }
        return result
    }
}

struct MenuBarLabel: View {
    @Environment(MirroringSessionHandler.self) private var sessionHandler

    var body: some View {
        Image(systemName: sessionHandler.receiverState == .receiving || sessionHandler.receiverState == .connecting
              ? "play.rectangle.fill" : "rectangle.on.rectangle")
            .font(.system(size: 13, weight: .medium))
    }
}

/// Always-mounted observer kept alive by the menu bar extra so an in-progress
/// session still opens the video window even when the main window is closed.
struct MenuBarLifecycleBridge: View {
    @Environment(MirroringSessionHandler.self) private var sessionHandler
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        EmptyView()
            .onChange(of: sessionHandler.receiverState) { _, newState in
                if newState == .connecting || newState == .receiving {
                    openWindow(id: "mirroring")
                }
            }
            .onAppear {
                if sessionHandler.receiverState != .idle {
                    openWindow(id: "mirroring")
                }
            }
    }
}

struct MenuBarMenu: View {
    @EnvironmentObject private var pairingViewModel: PairingViewModel
    @EnvironmentObject private var usbManager: USBDeviceManager
    @EnvironmentObject private var phonePresence: PhonePresenceDiscovery
    @EnvironmentObject private var router: AppNavigationRouter
    @EnvironmentObject private var updateChecker: UpdateChecker
    @Environment(MirroringSessionHandler.self) private var sessionHandler
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let model = MenuBarStatusModel.status(
            receiverState: sessionHandler.receiverState,
            pairedDevices: pairingViewModel.pairedDevices,
            wifiDeviceIds: phonePresence.presentDeviceIds,
            usbDevices: usbManager.devices,
            stats: sessionHandler.debugStats,
            videoSize: sessionHandler.videoSize,
            clipboardSendEnabled: sessionHandler.clipboardSendEnabled,
            clipboardReceiveEnabled: sessionHandler.clipboardReceiveEnabled,
            identityChangedDeviceIds: pairingViewModel.identityChangedDeviceIds
        )

        VStack(alignment: .leading, spacing: 8) {
            if let subtitle = model.subtitle {
                Button(action: {}) {
                    Text(subtitle)
                        .font(.mirroringCaption)
                        .foregroundStyle(.secondary)
                }
                .disabled(true)
            }

            Button(action: {}) {
                Text(model.title)
                    .font(.mirroringBody)
                    .fontWeight(.semibold)
            }
            .disabled(true)

            if let statsLine = model.statsLine {
                Button(action: {}) {
                    Text(statsLine)
                        .font(.mirroringCaption)
                        .foregroundStyle(.secondary)
                }
                .disabled(true)
            }

            if let clipboardLine = model.clipboardLine {
                Button(action: {}) {
                    Text(clipboardLine)
                        .font(.mirroringCaption)
                        .foregroundStyle(.secondary)
                }
                .disabled(true)
            }

            if updateChecker.showsUpdateInMenuBar, let latest = updateChecker.latestVersion {
                Button("Update available v\(latest)") {
                    updateChecker.checkForUpdates()
                }
                .font(.mirroringCaption)
            }

            Divider()

            Button("Open \(AppVariant.displayName)") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }

            Button("Pair New Device") {
                openWindow(id: "main")
                router.selection = .pair
                NSApp.activate(ignoringOtherApps: true)
            }

            Button("Show \(AppVariant.displayName) Window") {
                openWindow(id: "mirroring")
                NSApp.activate(ignoringOtherApps: true)
            }
            .disabled(!model.canShowVideoWindow)

            Button("Stop Mirroring") {
                sessionHandler.stop()
            }
            .disabled(!model.canStop)

            Divider()

            Button("Quit \(AppVariant.displayName)") {
                NSApp.terminate(nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }
}
