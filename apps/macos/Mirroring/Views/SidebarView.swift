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

            Button {
                NSWorkspace.shared.open(AppLinks.privacyPolicyURL)
            } label: {
                Label("Privacy Policy", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.plain)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .accessibilityLabel("Privacy Policy, opens in browser")
        }
    }
}
