import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarItem?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text("Mirroring")
                    .font(.mirroringHeadline)
                    .foregroundStyle(palette.text)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 16)

            VStack(spacing: 4) {
                ForEach(SidebarItem.allCases) { item in
                    sidebarButton(for: item)
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 0)

            Text("LAN only")
                .font(.mirroringCaption)
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
        .frame(minWidth: 220, idealWidth: 240, maxWidth: 280, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surface)
    }

    private func sidebarButton(for item: SidebarItem) -> some View {
        let isSelected = selection == item
        return Button {
            selection = item
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(item.title)
                    .font(.mirroringLabel)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? palette.onAccent : palette.text)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: Tokens.touchTarget, alignment: .leading)
            .background(
                isSelected ? palette.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: Tokens.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
