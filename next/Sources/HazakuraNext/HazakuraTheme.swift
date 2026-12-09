import SwiftUI

/// Presentation-only palette for the native second-generation workspace.
///
/// Each appearance supplies the same paper, ink, navigation and selection roles.
struct HazakuraPalette: Sendable {
    var windowBackground: Color
    var chrome: Color
    var navigation: Color
    var paper: Color
    var surface: Color
    var text: Color
    var mutedText: Color
    var faintText: Color
    var accent: Color
    var accentSoft: Color
    var accentStrong: Color
    var border: Color
    var borderStrong: Color
    var selection: Color
    let danger: Color
    let warning: Color
    var statusBar: Color
    var statusText: Color
    var codeBackground: Color
    var codeText: Color
    var editorCodeInk: Color
    var diffAddedBackground: Color
    var diffAddedHighlight: Color
    var diffRemovedBackground: Color
    var diffRemovedHighlight: Color
    var paperTopHighlight: Color
    var hover: Color

    static let light = HazakuraPalette(
        windowBackground: Color(hex: 0xEBEFE9),
        chrome: Color(hex: 0xF4F5F0),
        navigation: Color(hex: 0xE4EBE3),
        paper: Color(hex: 0xFAF9F5),
        surface: Color(hex: 0xFFFFFF),
        text: Color(hex: 0x25382F),
        mutedText: Color(hex: 0x606F64),
        faintText: Color(hex: 0x6F7D72),
        accent: Color(hex: 0x356B50),
        accentSoft: Color(hex: 0xDCEADA),
        accentStrong: Color(hex: 0x2A5A43),
        border: Color(hex: 0xDCE4D9),
        borderStrong: Color(hex: 0xC7D2C5),
        selection: Color(hex: 0xA8CDB8),
        danger: Color(hex: 0x9E3F43),
        warning: Color(hex: 0x997838),
        statusBar: Color(hex: 0xE4EBE3),
        statusText: Color(hex: 0x4E5D52),
        codeBackground: Color(hex: 0x1C2420),
        codeText: Color(hex: 0xF0F7F3),
        editorCodeInk: Color(hex: 0x28605E),
        diffAddedBackground: Color(hex: 0x2F7E4C).opacity(0.11),
        diffAddedHighlight: Color(hex: 0x2F7E4C).opacity(0.24),
        diffRemovedBackground: Color(hex: 0xA64449).opacity(0.11),
        diffRemovedHighlight: Color(hex: 0xA64449).opacity(0.24),
        paperTopHighlight: Color.white.opacity(0.55),
        hover: Color(hex: 0xE9EFE5),
    )

    static let dark = HazakuraPalette(
        windowBackground: Color(hex: 0x212523),
        chrome: Color(hex: 0x2B302E),
        navigation: Color(hex: 0x292E2B),
        paper: Color(hex: 0x242724),
        surface: Color(hex: 0x333834),
        text: Color(hex: 0xE8EBE5),
        mutedText: Color(hex: 0xA6B5A5),
        faintText: Color(hex: 0x8D9F91),
        accent: Color(hex: 0xAAD0AC),
        accentSoft: Color(hex: 0x354A3C),
        accentStrong: Color(hex: 0xBFE3C1),
        border: Color(hex: 0x3D443F),
        borderStrong: Color(hex: 0x4B614E),
        selection: Color(hex: 0x5F8A6F),
        danger: Color(hex: 0xC66B6F),
        warning: Color(hex: 0xB59045),
        statusBar: Color(hex: 0x222623),
        statusText: Color(hex: 0xC8D8C9),
        codeBackground: Color(hex: 0x0F1511),
        codeText: Color(hex: 0xE8EBE5),
        editorCodeInk: Color(hex: 0x8AD0BE),
        diffAddedBackground: Color(hex: 0x54B07A).opacity(0.16),
        diffAddedHighlight: Color(hex: 0x54B07A).opacity(0.32),
        diffRemovedBackground: Color(hex: 0xC66B6F).opacity(0.16),
        diffRemovedHighlight: Color(hex: 0xC66B6F).opacity(0.34),
        paperTopHighlight: Color.white.opacity(0.08),
        hover: Color(hex: 0x343D36),
    )
}

/// The resolved presentation theme for the current window.
struct HazakuraTheme {
    let palette: HazakuraPalette
    let colorScheme: ColorScheme

    private struct NamedThemeSpec {
        let paper: UInt32
        let surface: UInt32
        let chrome: UInt32
        let ink: UInt32
        let accent: UInt32
        let accentStrong: UInt32
        let muted: UInt32
        let codeBg: UInt32
        let codeFg: UInt32
        let editorCode: UInt32
        let isDark: Bool
    }

    init(colorScheme: ColorScheme, choice: WorkspaceSession.Appearance = .system) {
        self.colorScheme = colorScheme
        var base: HazakuraPalette = colorScheme == .dark ? .dark : .light
        let spec: NamedThemeSpec? = switch choice {
        case .yakou:
            NamedThemeSpec(paper: 0x1A1C26, surface: 0x141620, chrome: 0x171924,
                           ink: 0xE6E8F0, accent: 0x9C94EC, accentStrong: 0xB8B1F8,
                           muted: 0x979BB0, codeBg: 0x10121B, codeFg: 0xD8DCF0,
                           editorCode: 0x82BFB8, isDark: true)
        case .shokou:
            NamedThemeSpec(paper: 0xF9FBFE, surface: 0xEEF3F9, chrome: 0xF3F7FC,
                           ink: 0x223244, accent: 0x3D6E96, accentStrong: 0x2C5678,
                           muted: 0x5E7082, codeBg: 0x1D2835, codeFg: 0xE9F0F8,
                           editorCode: 0x765B78, isDark: false)
        case .edohigan:
            NamedThemeSpec(paper: 0xFFFCF9, surface: 0xF6F0EC, chrome: 0xFAF4F0,
                           ink: 0x3E3333, accent: 0x9A616E, accentStrong: 0x7D4A56,
                           muted: 0x786A6C, codeBg: 0x2B2324, codeFg: 0xF7ECEE,
                           editorCode: 0x506D68, isDark: false)
        case .shinkai:
            NamedThemeSpec(paper: 0x132E3B, surface: 0x0E2430, chrome: 0x102936,
                           ink: 0xD7EAEF, accent: 0xDFC793, accentStrong: 0xEEDBA8,
                           muted: 0x8FAEB7, codeBg: 0x091A23, codeFg: 0xCBE7EA,
                           editorCode: 0x84C8C0, isDark: true)
        case .crt:
            NamedThemeSpec(paper: 0x0D1810, surface: 0x0F1E14, chrome: 0x112216,
                           ink: 0xA8DFB0, accent: 0x62CF70, accentStrong: 0x8AE695,
                           muted: 0x78A17F, codeBg: 0x071009, codeFg: 0x96E3A0,
                           editorCode: 0xAEE07D, isDark: true)
        default:
            nil
        }
        if let spec {
            base.paper = Color(hex: spec.paper)
            base.surface = Color(hex: spec.surface)
            base.windowBackground = base.surface
            base.chrome = Color(hex: spec.chrome)
            base.navigation = base.surface
            base.statusBar = Color(hex: spec.chrome)
            base.text = Color(hex: spec.ink)
            base.accent = Color(hex: spec.accent)
            base.accentStrong = Color(hex: spec.accentStrong)
            base.accentSoft = base.accent.opacity(0.16)
            base.selection = base.accent.opacity(0.42)
            base.mutedText = Color(hex: spec.muted)
            base.statusText = base.mutedText
            base.faintText = base.mutedText.opacity(0.85)
            base.border = base.accent.opacity(spec.isDark ? 0.22 : 0.18)
            base.borderStrong = base.accent.opacity(0.38)
            base.hover = base.accent.opacity(0.12)
            base.codeBackground = Color(hex: spec.codeBg)
            base.codeText = Color(hex: spec.codeFg)
            base.editorCodeInk = Color(hex: spec.editorCode)
            base.paperTopHighlight = Color.white.opacity(spec.isDark ? 0.08 : 0.6)
        }
        palette = base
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
    var editorCodeInk: Color { palette.editorCodeInk }
    var diffAddedBackground: Color { palette.diffAddedBackground }
    var diffAddedHighlight: Color { palette.diffAddedHighlight }
    var diffRemovedBackground: Color { palette.diffRemovedBackground }
    var diffRemovedHighlight: Color { palette.diffRemovedHighlight }
    var paperTopHighlight: Color { palette.paperTopHighlight }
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
    func hazakuraTheme(_ colorScheme: ColorScheme, choice: WorkspaceSession.Appearance = .system) -> some View {
        let theme = HazakuraTheme(colorScheme: colorScheme, choice: choice)
        return environment(\.hazakuraTheme, theme)
            .tint(.accentColor)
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

/// Native behind-window blending lets the window frame and sidebar share the desktop material.
struct WorkspaceWindowMaterial: NSViewRepresentable {
    let strength: WritingOptions.MaterialStrength

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.state = .followsWindowActiveState
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        // The compositor blends the desktop. Preserve a readable sidebar even at the lightest setting.
        view.alphaValue = switch strength { case .off, .quiet: 1; case .normal: 0.86; case .clear: 0.64 }
    }
}

private struct WorkspaceToolSurface: ViewModifier {
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        if reduceTransparency || contrast == .increased {
            content.background(theme.surface, in: shape)
                .overlay { shape.strokeBorder(theme.borderStrong).allowsHitTesting(false) }
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    func workspaceToolSurface(radius: CGFloat = 16) -> some View {
        modifier(WorkspaceToolSurface(radius: radius))
    }
}

extension EnvironmentValues {
    @Entry var workspaceIsComposing = false
}

/// Keep controls in their last committed appearance while the editor owns marked text.
/// Action handlers still check their current availability at the point of use.
private struct WorkspaceControlAvailability: ViewModifier {
    @Environment(\.workspaceIsComposing) private var composing
    @State private var lastDisabled: Bool?
    let disabled: Bool
    let disabledOpacity: Double

    func body(content: Content) -> some View {
        let visuallyDisabled = composing ? (lastDisabled ?? disabled) : disabled
        content
            .disabled(visuallyDisabled)
            .opacity(visuallyDisabled ? disabledOpacity : 1)
            .allowsHitTesting(!disabled)
            .accessibilityRespondsToUserInteraction(!disabled)
            .onChange(of: composing ? nil : disabled, initial: true) { _, committed in
                if let committed { lastDisabled = committed }
            }
    }
}

extension View {
    func workspaceControlDisabled(_ disabled: Bool, opacity: Double = 1) -> some View {
        modifier(WorkspaceControlAvailability(disabled: disabled, disabledOpacity: opacity))
    }
}

/// A quiet icon button used in title bars, pane headers, and tab strips.
struct HazakuraIconButton: View {
    let systemImage: String
    let label: String
    var help: String?
    var isOn = false
    var isDisabled = false
    let action: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button {
            if !isDisabled { action() }
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 26, height: 24)
                .foregroundStyle(isOn ? theme.accentStrong : (hovering ? theme.text : theme.mutedText))
                .background(background, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .workspaceControlDisabled(isDisabled, opacity: 0.32)
        .accessibilityLabel(Text(label))
        .help(help ?? label)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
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
    var iconOnly = false
    var emphasized = false
    var isDisabled = false
    let action: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button {
            if !isDisabled { action() }
        } label: {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .medium))
                }
                if !iconOnly {
                    Text(title)
                        .font(.system(size: 12.5, weight: emphasized ? .medium : .regular))
                }
            }
            .padding(.horizontal, 11)
            .frame(minWidth: iconOnly ? 34 : nil, minHeight: 30)
            .foregroundStyle(emphasized ? theme.accentStrong : theme.text)
            .background(background, in: .capsule)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .workspaceControlDisabled(isDisabled, opacity: 0.45)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .help(title)
    }

    private var background: Color {
        if emphasized { return hovering ? theme.selection : theme.accentSoft }
        return hovering ? theme.accentSoft : .clear
    }
}

/// Secondary section label used by the sidebar and inspector panes.
struct HazakuraSectionLabel: View {
    let title: String
    var points: CGFloat = 11
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        Text(title)
            .font(.system(size: points, weight: .medium))
            .foregroundStyle(theme.mutedText)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button {
            if !isDisabled { action() }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(hovering ? theme.accentSoft : .clear, in: .rect(cornerRadius: 4))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .workspaceControlDisabled(isDisabled, opacity: 0.45)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .help(title)
    }
}

extension View {
    /// Sheet presentation inherits the window's active theme palette even if the
    /// presenting subtree did not set the environment explicitly.
    func hazakuraSheet(choice: WorkspaceSession.Appearance = .system) -> some View {
        modifier(HazakuraSheetModifier(choice: choice))
    }
}

private struct HazakuraSheetModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let choice: WorkspaceSession.Appearance

    func body(content: Content) -> some View {
        let resolvedScheme: ColorScheme = switch choice {
        case .light, .shokou, .edohigan: .light
        case .dark, .yakou, .shinkai, .crt: .dark
        case .system: colorScheme
        }
        let theme = HazakuraTheme(colorScheme: resolvedScheme, choice: choice)
        content
            .environment(\.hazakuraTheme, theme)
            .tint(.accentColor)
            .foregroundStyle(theme.text)
            .background(theme.paper)
    }
}
