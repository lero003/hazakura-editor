import AppKit

extension NSAppearance {
    var hazakuraIsDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

extension NSColor {
    /// The editor is plain text; these colors describe its presentation only.
    static let hazakuraEditorText = NSColor(name: nil) { appearance in
        appearance.hazakuraIsDark
            ? NSColor(srgbRed: 0.898, green: 0.929, blue: 0.875, alpha: 1)
            : NSColor(srgbRed: 0.141, green: 0.212, blue: 0.176, alpha: 1)
    }

    static let hazakuraEditorCaret = NSColor(name: nil) { appearance in
        appearance.hazakuraIsDark
            ? NSColor(srgbRed: 0.667, green: 0.816, blue: 0.675, alpha: 1)
            : NSColor(srgbRed: 0.208, green: 0.420, blue: 0.314, alpha: 1)
    }

    static let hazakuraEditorSelection = NSColor(name: nil) { appearance in
        appearance.hazakuraIsDark
            ? NSColor(srgbRed: 0.373, green: 0.541, blue: 0.435, alpha: 1)
            : NSColor(srgbRed: 0.659, green: 0.804, blue: 0.722, alpha: 1)
    }

}
