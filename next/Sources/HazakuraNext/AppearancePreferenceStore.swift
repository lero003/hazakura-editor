import Foundation

/// Explicit presentation choices for the normal development app, isolated from manuscripts and system settings.
@MainActor
struct AppearancePreferenceStore {
    private static let developmentDomain = "dev.hazakura.editor.next.dev.presentation"
    private static let key = "appearance"
    private static let readerTextSizeKey = "readerTextSize"
    private static let menuLanguageKey = "menuLanguage"
    private let domain: String
    private let defaults: UserDefaults

    static func development() -> Self? { Self(suiteName: developmentDomain) }

    init?(suiteName: String) {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
        domain = suiteName
    }

    var openDocumentsExpanded: Bool {
        defaults.persistentDomain(forName: domain)?["openDocumentsExpanded"] as? Bool ?? true
    }

    func saveOpenDocumentsExpanded(_ expanded: Bool) { defaults.set(expanded, forKey: "openDocumentsExpanded") }

    func writingOptions() -> WritingOptions {
        guard let data = defaults.persistentDomain(forName: domain)?["writingOptions.v1"] as? Data,
              let options = try? JSONDecoder().decode(WritingOptions.self, from: data) else { return .init() }
        return options
    }

    func saveWritingOptions(_ options: WritingOptions) {
        if let data = try? JSONEncoder().encode(options) { defaults.set(data, forKey: "writingOptions.v1") }
    }

    func load() -> WorkspaceSession.Appearance {
        // No fallback search or migration from a different domain; unknown values are not rewritten on load.
        switch defaults.persistentDomain(forName: domain)?[Self.key] as? String {
        case "light": .light
        case "dark": .dark
        case "yakou": .yakou
        case "shokou": .shokou
        case "edohigan": .edohigan
        case "shinkai": .shinkai
        case "crt": .crt
        default: .system
        }
    }

    func save(_ choice: WorkspaceSession.Appearance) {
        switch choice {
        case .system: defaults.removeObject(forKey: Self.key)
        case .light: defaults.set("light", forKey: Self.key)
        case .dark: defaults.set("dark", forKey: Self.key)
        case .yakou: defaults.set("yakou", forKey: Self.key)
        case .shokou: defaults.set("shokou", forKey: Self.key)
        case .edohigan: defaults.set("edohigan", forKey: Self.key)
        case .shinkai: defaults.set("shinkai", forKey: Self.key)
        case .crt: defaults.set("crt", forKey: Self.key)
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

    var needsInitialLanguageChoice: Bool {
        let record = defaults.persistentDomain(forName: domain)
        return record?["didChooseDisplayLanguage"] as? Bool != true && record?[Self.menuLanguageKey] == nil
    }

    func finishInitialLanguageChoice(_ language: WorkspaceMenuLanguage) {
        saveMenuLanguage(language)
        defaults.set(true, forKey: "didChooseDisplayLanguage")
    }

    func loadMenuLanguage() -> WorkspaceMenuLanguage {
        guard let value = defaults.persistentDomain(forName: domain)?[Self.menuLanguageKey] as? String else {
            return .japanese
        }
        return WorkspaceMenuLanguage(rawValue: value) ?? .japanese
    }

    func saveMenuLanguage(_ language: WorkspaceMenuLanguage) {
        if language == .japanese { defaults.removeObject(forKey: Self.menuLanguageKey) }
        else { defaults.set(language.rawValue, forKey: Self.menuLanguageKey) }
    }

    func loadHiddenSidePanes() -> Set<WorkspaceSession.SidePane> {
        let domainValues = defaults.persistentDomain(forName: domain)
        return Set(WorkspaceSession.SidePane.allCases.filter { pane in
            domainValues?[Self.visibilityKey(for: pane)] as? String == "hidden"
        })
    }

    func saveSidePane(_ pane: WorkspaceSession.SidePane, hidden: Bool) {
        let key = Self.visibilityKey(for: pane)
        if hidden { defaults.set("hidden", forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    private static func visibilityKey(for pane: WorkspaceSession.SidePane) -> String {
        switch pane {
        case .documents: "documentsPaneVisibility"
        case .preview: "previewPaneVisibility"
        }
    }
}

struct WritingOptions: Codable, Equatable {
    var livePreview = true
    var wraps = true
    var invisibleCharacters = false
    var spelling = false
    var tabWidth = 2
    var focusSize = 18.0
    var typewriter = false
    var lMode = false
    var materialStrength = MaterialStrength.normal
    var automaticBackups = false
    var assistDiffExpanded = true
    // Absence in a previously saved settings record means opt-out.
    private var assistDisabled: Bool?
    var localAssistEnabled: Bool {
        get { assistDisabled != true }
        set { assistDisabled = newValue ? nil : true }
    }
    private var gemmaEnabled: Bool?
    var coreAIEnabled: Bool {
        get { gemmaEnabled == true }
        set { gemmaEnabled = newValue ? true : nil }
    }
    var allowExternalFiles = false
    var allowHTTPSImages = false
    var embedImages = true
    private var disablePreviewSoftBreaks: Bool?
    var previewSoftBreaks: Bool {
        get { disablePreviewSoftBreaks != true }
        set { disablePreviewSoftBreaks = newValue ? nil : true }
    }
    private var disableSmartEditing: Bool?
    var smartEditing: Bool {
        get { disableSmartEditing != true }
        set { disableSmartEditing = newValue ? nil : true }
    }
    private var disableSyntaxHighlighting: Bool?
    var syntaxHighlighting: Bool {
        get { disableSyntaxHighlighting != true }
        set { disableSyntaxHighlighting = newValue ? nil : true }
    }
    private var disableThemeAnimation: Bool?
    var themeAnimation: Bool {
        get { disableThemeAnimation != true }
        set { disableThemeAnimation = newValue ? nil : true }
    }

    func forDistribution(isDirectRelease: Bool) -> Self {
        guard isDirectRelease else { return self }
        var options = self
        options.localAssistEnabled = false
        options.coreAIEnabled = false
        options.allowHTTPSImages = false
        return options
    }

    enum MaterialStrength: String, Codable {
        case off, quiet, normal, clear
    }
}
