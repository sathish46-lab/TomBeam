import SwiftUI

struct Palette {
    let background: Color
    let surface: Color
    let surfaceRaised: Color
    let outline: Color
    let text: Color
    let textSecondary: Color
    let accent: Color
    let accentText: Color
    let onAccent: Color
    let success: Color
    let successText: Color
    let error: Color
    let errorText: Color
    let onError: Color
}

extension Color {
    init(hex: UInt32) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }
}

enum Tokens {
    static let radius: CGFloat = 12
    static let spacing: CGFloat = 8
    static let screenPadding: CGFloat = 24
    static let cardPadding: CGFloat = 16
    static let buttonMinHeight: CGFloat = 44
    static let touchTarget: CGFloat = 44

    static let dark = Palette(
        background: Color(hex: 0x0B0D12),
        surface: Color(hex: 0x151922),
        surfaceRaised: Color(hex: 0x1C2230),
        outline: Color(hex: 0x252B38),
        text: Color(hex: 0xE8EBF2),
        textSecondary: Color(hex: 0x9AA3B2),
        accent: Color(hex: 0x5B8CFF),
        accentText: Color(hex: 0x5B8CFF),
        onAccent: Color(hex: 0x0B0D12),
        success: Color(hex: 0x35C48B),
        successText: Color(hex: 0x35C48B),
        error: Color(hex: 0xFF5D6C),
        errorText: Color(hex: 0xFF5D6C),
        onError: Color(hex: 0x0B0D12)
    )

    static let light = Palette(
        background: Color(hex: 0xF4F6FA),
        surface: Color(hex: 0xFFFFFF),
        surfaceRaised: Color(hex: 0xE9EEF7),
        outline: Color(hex: 0xDCE2ED),
        text: Color(hex: 0x10141C),
        textSecondary: Color(hex: 0x566070),
        accent: Color(hex: 0x5B8CFF),
        accentText: Color(hex: 0x2F55C7),
        onAccent: Color(hex: 0x0B0D12),
        success: Color(hex: 0x35C48B),
        successText: Color(hex: 0x0B7A55),
        error: Color(hex: 0xFF5D6C),
        errorText: Color(hex: 0xC92A3E),
        onError: Color(hex: 0x0B0D12)
    )
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Tokens.dark
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}
