import Foundation

/// Explicit presentation choices for the normal development app, isolated from manuscripts and system settings.
@MainActor
struct AppearancePreferenceStore {
    private static let developmentDomain = "dev.hazakura.editor.next.dev.presentation"
    private static let key = "appearance"
    private static let readerTextSizeKey = "readerTextSize"
    private let domain: String
    private let defaults: UserDefaults

    static func development() -> Self? { Self(suiteName: developmentDomain) }

    init?(suiteName: String) {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
        domain = suiteName
    }

    func load() -> WorkspaceSession.Appearance {
        // No fallback search or migration from a different domain; unknown values are not rewritten on load.
        switch defaults.persistentDomain(forName: domain)?[Self.key] as? String {
        case "light": .light
        case "dark": .dark
        default: .system
        }
    }

    func save(_ choice: WorkspaceSession.Appearance) {
        switch choice {
        case .system: defaults.removeObject(forKey: Self.key)
        case .light: defaults.set("light", forKey: Self.key)
        case .dark: defaults.set("dark", forKey: Self.key)
        }
    }

    func loadReaderTextSize() -> MarkdownReaderTextSize {
        let value = defaults.persistentDomain(forName: domain)?[Self.readerTextSizeKey] as? String
        return value == "large" ? .large : .standard
    }

    func saveReaderTextSize(_ size: MarkdownReaderTextSize) {
        switch size {
        case .standard: defaults.removeObject(forKey: Self.readerTextSizeKey)
        case .large: defaults.set("large", forKey: Self.readerTextSizeKey)
        }
    }
}
