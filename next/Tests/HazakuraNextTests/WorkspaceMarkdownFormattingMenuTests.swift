import AppKit
import Foundation
import HazakuraNextEditor
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceMarkdownFormattingMenuTests {
    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func editMenuNamesMarkdownBoldWithoutAShortcut(_ language: WorkspaceMenuLanguage) throws {
        let domain = "WorkspaceMarkdownFormattingMenuTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let delegate = ScratchApplicationDelegate(source: "合成原稿", appearanceStore: store)
        let menu = try #require(delegate.makeMainMenu().item(withTitle: language.title("編集", "Edit", "へんしゅう"))?.submenu)
        let item = try #require(menu.item(withTitle: language.title("選択範囲を太字にする（Markdown）",
            "Bold Selection (Markdown)", "えらんだぶんをふとじにする（Markdown）")))

        #expect(item.target === delegate)
        #expect(item.action != nil)
        #expect(item.keyEquivalent.isEmpty)
        #expect(delegate.validateMenuItem(item) == false)
    }

    @Test func boldMenuEditsOnlyTheCurrentSelectionInTheKeyWorkspace() throws {
        let source = "前 さくら 後"
        let delegate = ScratchApplicationDelegate(source: source)
        let window = MenuWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        window.contentViewController = nil
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let coordinator = TextKitEditor(initialText: source, documentID: id, canEdit: { session.canEditSource },
            onCompositionChange: { session.tabs.setComposing($0, in: id) }) { text in
            session.applyCommittedSource(text, to: id)
        }.makeCoordinator()
        let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
        let editor = try #require(scroll.documentView as? NSTextView)
        defer {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }
        window.contentView = scroll
        try #require(window.makeFirstResponder(editor) && window.firstResponder === editor)
        let menu = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
        let item = try #require(menu.item(withTitle: "選択範囲を太字にする（Markdown）"))
        let action = try #require(item.action)

        editor.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(delegate.validateMenuItem(item) == false)
        _ = delegate.perform(action, with: item)
        #expect(editor.string == source)

        editor.setSelectedRange(NSRange(location: 2, length: 3))
        try #require(delegate.validateMenuItem(item))
        window.reportsKey = false
        #expect(delegate.validateMenuItem(item) == false)
        _ = delegate.perform(action, with: item)
        #expect(editor.string == source)
        #expect(session.tabs.selectedTab?.document.source == source)

        window.reportsKey = true
        _ = delegate.perform(action, with: item)
        #expect(editor.string == "前 **さくら** 後")
        #expect(session.tabs.selectedTab?.document.source == "前 **さくら** 後")
    }

    private final class MenuWindow: NSWindow {
        var reportsKey = true
        override var isKeyWindow: Bool { reportsKey }
        override var isVisible: Bool { true }
    }
}
