import AppKit
import Testing
@testable import HazakuraNext

@MainActor struct EditorHelpTests {
    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func candidateHelpIncludesEveryTopicInTheSelectedLanguage(_ language: WorkspaceMenuLanguage) throws {
        let domain = "HelpMenuTests." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let delegate = ScratchApplicationDelegate(source: "", appearanceStore: store, showsDevelopmentMenu: false)
        let bar = delegate.makeMainMenu()
        let help = try #require(bar.items.last?.submenu)
        #expect(!bar.items.contains { $0.title == language.title("開発用", "Development", "かいはつよう") })
        #expect(help.items.map(\.title) == EditorHelpTopic.allCases.map { $0.title(language) })
        for item in help.items {
            #expect(item.target === delegate)
            #expect(delegate.validateMenuItem(item))
            let id = try #require(item.representedObject as? String)
            let page = try #require(EditorHelpTopic(rawValue: id))
            #expect(!page.paragraphs(english: language == .english).isEmpty)
        }
    }

    @Test func supportCopyOnlyContainsWhitelistedBuildAndPreferenceFields() throws {
        var options = WritingOptions()
        options.allowHTTPSImages = true
        let json = EditorSupportSnapshot(options: options).json
        let fields = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(Set(fields.keys) == ["version", "build", "lane", "macOS", "wrapsLines", "lMode", "livePreview", "automaticBackups", "allowsHTTPSImages"])
        #expect(fields["allowsHTTPSImages"] as? Bool == true)
    }

    @Test func paletteUsesMenuTargetsAndPreservesDifferentModifierShortcuts() throws {
        let delegate = ScratchApplicationDelegate(source: "")
        let menu = delegate.makeMainMenu()
        let palette = try #require(menu.item(withTitle: "表示")?.submenu?.item(withTitle: "コマンドを検索…"))
        let selector = try #require(palette.action)
        let entry = EditorCommand(item: palette, section: "表示", id: ObjectIdentifier(palette))
        #expect(entry.shortcut == "⇧⌘P")
        let commands = EditorCommand.collect(from: menu, target: delegate, excluding: selector)
        #expect(commands.contains { $0.item.title == "プライバシーポリシー" })
        #expect(!commands.contains { $0.item === palette || $0.item.title == "新規タブ" })
        #expect(commands.allSatisfy { $0.item.target === delegate })
    }
}
