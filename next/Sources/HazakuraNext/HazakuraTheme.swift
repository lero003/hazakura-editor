import SwiftUI

/// Presentation-only palette for the native second-generation workspace.
///
/// The values mirror the first-generation light/dark chrome so the two apps read as
/// the same product. Nothing here owns document state, storage, or editor behavior.
struct HazakuraPalette: Sendable {
    let windowBackground: Color
    let chrome: Color
    let navigation: Color
    let paper: Color
    let surface: Color
    let text: Color
    let mutedText: Color
    let faintText: Color
    let accent: Color
    let accentSoft: Color
    let accentStrong: Color
    let border: Color
    let borderStrong: Color
    let selection: Color
    let danger: Color
    let warning: Color
    let statusBar: Color
    let statusText: Color
    let codeBackground: Color
    let codeText: Color
    let hover: Color

    static let light = HazakuraPalette(
        windowBackground: Color(hex: 0xF4F6F1),
        chrome: Color(hex: 0xF7F8F5),
        navigation: Color(hex: 0xEEF2EC),
        paper: Color(hex: 0xFFFEFB),
        surface: Color(hex: 0xFFFFFF),
        text: Color(hex: 0x24362D),
        mutedText: Color(hex: 0x606F64),
        faintText: Color(hex: 0x6F7D72),
        accent: Color(hex: 0x356B50),
        accentSoft: Color(hex: 0xE1ECDF),
        accentStrong: Color(hex: 0x2A5A43),
        border: Color(hex: 0xDCE4D9),
        borderStrong: Color(hex: 0xC7D2C5),
        selection: Color(hex: 0xA8CDB8),
        danger: Color(hex: 0x9E3F43),
        warning: Color(hex: 0x997838),
        statusBar: Color(hex: 0xEEF2EC),
        statusText: Color(hex: 0x4E5D52),
        codeBackground: Color(hex: 0x1C2420),
        codeText: Color(hex: 0xF0F7F3),
        hover: Color(hex: 0xE9EFE5),
    )

    static let dark = HazakuraPalette(
        windowBackground: Color(hex: 0x141C17),
        chrome: Color(hex: 0x18241E),
        navigation: Color(hex: 0x142019),
        paper: Color(hex: 0x1D2A23),
        surface: Color(hex: 0x25332A),
        text: Color(hex: 0xE5EDDF),
        mutedText: Color(hex: 0xA6B5A5),
        faintText: Color(hex: 0x8D9F91),
        accent: Color(hex: 0xAAD0AC),
        accentSoft: Color(hex: 0x2E4935),
        accentStrong: Color(hex: 0xBFE3C1),
        border: Color(hex: 0x38493C),
        borderStrong: Color(hex: 0x4B614E),
        selection: Color(hex: 0x5F8A6F),
        danger: Color(hex: 0xC66B6F),
        warning: Color(hex: 0xB59045),
        statusBar: Color(hex: 0x101814),
        statusText: Color(hex: 0xC8D8C9),
        codeBackground: Color(hex: 0x0F1511),
        codeText: Color(hex: 0xE5EDDF),
        hover: Color(hex: 0x1F2D25),
    )
}

/// The resolved presentation theme. Only light and dark are exposed by the app today.
struct HazakuraTheme {
    let palette: HazakuraPalette
    let colorScheme: ColorScheme

    init(colorScheme: ColorScheme) {
        self.colorScheme = colorScheme
        self.palette = colorScheme == .dark ? .dark : .light
    }

    var windowBackground: Color { palette.windowBackground }
    var chrome: Color { palette.chrome }
    var navigation: Color { palette.navigation }
    var paper: Color { palette.paper }
    var surface: Color { palette.surface }
    var text: Color { palette.text }
    var mutedText: Color { palette.mutedText }
    var faintText: Color { palette.faintText }
    var accent: Color { palette.accent }
    var accentSoft: Color { palette.accentSoft }
    var accentStrong: Color { palette.accentStrong }
    var border: Color { palette.border }
    var borderStrong: Color { palette.borderStrong }
    var selection: Color { palette.selection }
    var danger: Color { palette.danger }
    var warning: Color { palette.warning }
    var statusBar: Color { palette.statusBar }
    var statusText: Color { palette.statusText }
    var codeBackground: Color { palette.codeBackground }
    var codeText: Color { palette.codeText }
    var hover: Color { palette.hover }
}

private struct HazakuraThemeKey: EnvironmentKey {
    static let defaultValue = HazakuraTheme(colorScheme: .light)
}

extension EnvironmentValues {
    var hazakuraTheme: HazakuraTheme {
        get { self[HazakuraThemeKey.self] }
        set { self[HazakuraThemeKey.self] = newValue }
    }
}

extension View {
    /// Installs the shared palette and system tint for this subtree. Sheets inherit it.
    func hazakuraTheme(_ colorScheme: ColorScheme) -> some View {
        let theme = HazakuraTheme(colorScheme: colorScheme)
        return environment(\.hazakuraTheme, theme)
            .tint(theme.accent)
            .foregroundStyle(theme.text)
    }

}


extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

// MARK: - Shared chrome parts

/// A quiet icon button used in title bars, pane headers, and tab strips.
struct HazakuraIconButton: View {
    let systemImage: String
    let label: String
    var help: String?
    var isOn = false
    var isDisabled = false
    let action: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 26, height: 24)
                .foregroundStyle(isOn ? theme.accent : theme.mutedText)
                .background(background, in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(Text(label))
        .help(help ?? label)
        .onHover { hovering = $0 }
        .opacity(isDisabled ? 0.45 : 1)
    }

    private var background: Color {
        if isOn { return theme.accentSoft }
        return hovering ? theme.hover : .clear
    }
}

/// Text + optional icon action for the primary toolbar.
struct HazakuraToolbarButton: View {
    let title: String
    var systemImage: String?
    var emphasized = false
    var isDisabled = false
    let action: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: emphasized ? .semibold : .medium))
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .foregroundStyle(emphasized ? theme.text : theme.mutedText)
            .background(background, in: .rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(emphasized ? theme.borderStrong : .clear, lineWidth: 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .help(title)
    }

    private var background: Color {
        if emphasized { return hovering ? theme.accentSoft : theme.surface }
        return hovering ? theme.accentSoft : .clear
    }
}

/// Small uppercase section label used by the sidebar and inspector panes.
struct HazakuraSectionLabel: View {
    let title: String
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.02)
            .foregroundStyle(theme.faintText)
            .textCase(.uppercase)
    }
}


/// Unobtrusive inline notice used for transient warnings and recovery state.
struct HazakuraNotice: View {
    let text: String
    var systemImage: String = "info.circle"
    var tint: Color?
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint ?? theme.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.accentSoft.opacity(0.55))
        .overlay(alignment: .top) {
            Rectangle().fill(theme.border).frame(height: 1)
        }
    }
}

/// A compact text action used inside transient notices and sheet footers.
struct HazakuraInlineAction: View {
    let title: String
    var isDisabled = false
    let action: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(hovering ? theme.accentSoft : .clear, in: .rect(cornerRadius: 4))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .help(title)
    }
}

extension View {
    /// Sheet presentation inherits the window's light/dark palette even if the
    /// presenting subtree did not set the environment explicitly.
    func hazakuraSheet() -> some View {
        modifier(HazakuraSheetModifier())
    }
}

private struct HazakuraSheetModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let theme = HazakuraTheme(colorScheme: colorScheme)
        content
            .environment(\.hazakuraTheme, theme)
            .tint(theme.accent)
            .foregroundStyle(theme.text)
            .background(theme.paper)
    }
}
