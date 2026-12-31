import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarItem?

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(SidebarItem.allCases) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .tag(item)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .accessibilityLabel("Sections")

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                SidebarIconButton(
                    systemImage: "bug",
                    accessibilityLabel: "Bug Report, opens GitHub issue page",
                    help: "Bug Report"
                ) {
                    NSWorkspace.shared.open(AppLinks.bugReportURL)
                }
                SidebarIconButton(
                    systemImage: "arrow.up.right.square",
                    accessibilityLabel: "Privacy Policy, opens in browser",
                    help: "Privacy Policy"
                ) {
                    NSWorkspace.shared.open(AppLinks.privacyPolicyURL)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

private struct SidebarIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }
}
