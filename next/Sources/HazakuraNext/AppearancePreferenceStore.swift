import Foundation

/// The normal development app's explicit appearance choice, not the system's effective appearance.
@MainActor
struct AppearancePreferenceStore {
    private static let developmentDomain = "dev.hazakura.editor.next.dev.presentation"
    private static let key = "appearance"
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
}
