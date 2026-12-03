import AppKit
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct AppearancePreferenceTests {
    @Test func explicitChoicesPersistAsStringsAndSystemRemovesOnlyAppearance() throws {
        let suite = try TestDefaults()
        defer { suite.remove() }
        suite.defaults.set("keep", forKey: "unrelated")
        let store = try #require(AppearancePreferenceStore(suiteName: suite.name))
        let session = WorkspaceSession(source: "# 原稿", appearanceStore: store)
        let window = makeWindow()
        defer { window.close() }
        session.window = window
        try #require(session.canSetAppearance)

        session.setAppearance(.light)
        #expect(window.appearance?.name == .aqua)
        #expect(suite.record as? [String: String] == ["appearance": "light", "unrelated": "keep"])
        let reopened = try #require(AppearancePreferenceStore(suiteName: suite.name))
        #expect(reopened.load() == .light)

        session.setAppearance(.dark)
        #expect(window.appearance?.name == .darkAqua)
        #expect(suite.record as? [String: String] == ["appearance": "dark", "unrelated": "keep"])
        #expect(reopened.load() == .dark)

        session.setAppearance(.system)
        #expect(window.appearance == nil)
        #expect(suite.record as? [String: String] == ["unrelated": "keep"])
        #expect(reopened.load() == .system)
    }

    enum InvalidRecord: CaseIterable, Sendable { case missing, unknownString, wrongType }

    @Test(arguments: InvalidRecord.allCases)
    func missingOrUnrecognizedValuesFollowSystemWithoutRewritingDefaults(_ input: InvalidRecord) throws {
        let suite = try TestDefaults()
        defer { suite.remove() }
        var record: [String: Any] = ["unrelated": "keep"]
        switch input {
        case .missing: break
        case .unknownString: record["appearance"] = "future-appearance"
        case .wrongType: record["appearance"] = Data("dark".utf8)
        }
        suite.defaults.setPersistentDomain(record, forName: suite.name)
        let store = try #require(AppearancePreferenceStore(suiteName: suite.name))

        #expect(store.load() == .system)
        #expect(NSDictionary(dictionary: suite.record) == NSDictionary(dictionary: record))
    }

    @Test(arguments: ["light", "dark"])
    func prepareWindowRestoresThePersistedOverrideWithoutShowingTheWindow(_ savedValue: String) throws {
        let suite = try TestDefaults()
        defer { suite.remove() }
        let record = ["appearance": savedValue, "unrelated": "keep"]
        suite.defaults.setPersistentDomain(record, forName: suite.name)
        let store = try #require(AppearancePreferenceStore(suiteName: suite.name))
        let delegate = ScratchApplicationDelegate(source: "# 新しい原稿", appearanceStore: store)

        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let expectedName: NSAppearance.Name = savedValue == "light" ? .aqua : .darkAqua
        let expectedChoice: WorkspaceSession.Appearance = savedValue == "light" ? .light : .dark
        #expect(window.isVisible == false)
        #expect(window.appearance?.name == expectedName)
        #expect(session.appearance == expectedChoice)
        #expect(suite.record as? [String: String] == record)
    }

    @Test func modelCompositionBlocksSavingOrClearingTheChoiceAndDoesNotReplayIt() throws {
        let suite = try TestDefaults()
        defer { suite.remove() }
        let store = try #require(AppearancePreferenceStore(suiteName: suite.name))
        let session = WorkspaceSession(source: "# 原稿", appearanceStore: store)
        let window = makeWindow()
        defer { window.close() }
        session.window = window
        let tab = try #require(session.tabs.selectedID)
        session.setAppearance(.dark)
        try #require(store.load() == .dark)

        session.tabs.setComposing(true, in: tab)
        try #require(session.tabs.isComposing)
        try #require(session.hasNativeMarkedText == false)
        #expect(session.canSetAppearance == false)
        session.setAppearance(.light)
        #expect(suite.record["appearance"] as? String == "dark")
        session.setAppearance(.system)
        #expect(suite.record["appearance"] as? String == "dark")
        #expect(window.appearance?.name == .darkAqua)

        session.tabs.setComposing(false, in: tab)
        try #require(session.canSetAppearance)
        #expect(suite.record["appearance"] as? String == "dark")
        #expect(window.appearance?.name == .darkAqua)
        session.setAppearance(.light)
        #expect(suite.record["appearance"] as? String == "light")
        #expect(window.appearance?.name == .aqua)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private struct TestDefaults {
        let name: String
        let defaults: UserDefaults

        init() throws {
            let name = "dev.hazakura.editor.next.test.appearance.\(UUID())"
            defaults = try #require(UserDefaults(suiteName: name))
            self.name = name
        }

        var record: [String: Any] { defaults.persistentDomain(forName: name) ?? [:] }
        func remove() { defaults.removePersistentDomain(forName: name) }
    }
}
