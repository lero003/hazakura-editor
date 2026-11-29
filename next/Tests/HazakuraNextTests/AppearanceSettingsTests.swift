import AppKit
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct AppearanceSettingsTests {
    @Test func explicitApprovalAppliesAndPersistsChoiceAndSystemReset() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let session = fixture.session
        try #require(session.canRequestAppearanceSettings)

        session.requestAppearanceSettings()
        let change = try #require(session.appearanceSettingsRequest)
        #expect(change.initialChoice == .light)
        #expect(session.isBusy)
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(fixture.record == Fixture.initialRecord)

        #expect(session.confirmAppearanceSettings(change.id, choice: .dark))
        #expect(session.appearanceSettingsRequest == nil)
        #expect(session.isBusy == false)
        #expect(fixture.window.appearance?.name == .darkAqua)
        #expect(fixture.record == ["appearance": "dark", "unrelated": "keep"])
        #expect(session.confirmAppearanceSettings(change.id, choice: .light) == false)

        session.requestAppearanceSettings()
        let reset = try #require(session.appearanceSettingsRequest)
        #expect(reset.initialChoice == .dark)
        #expect(session.confirmAppearanceSettings(reset.id, choice: .system))
        #expect(session.appearanceSettingsRequest == nil)
        #expect(session.isBusy == false)
        #expect(fixture.window.appearance == nil)
        #expect(fixture.record == ["unrelated": "keep"])
    }

    @Test func cancellationLeavesChoiceUntouchedAndExpiresOnlyItsOwnRequest() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let session = fixture.session

        session.requestAppearanceSettings()
        let cancelled = try #require(session.appearanceSettingsRequest)
        #expect(session.canRequestAppearanceSettings == false)
        session.requestAppearanceSettings()
        #expect(session.appearanceSettingsRequest?.id == cancelled.id)

        session.dismissAppearanceSettings(cancelled.id)
        #expect(session.appearanceSettingsRequest == nil)
        #expect(session.isBusy == false)
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(fixture.record == Fixture.initialRecord)

        session.requestAppearanceSettings()
        let current = try #require(session.appearanceSettingsRequest)
        try #require(current.id != cancelled.id)
        session.dismissAppearanceSettings(cancelled.id)
        #expect(session.confirmAppearanceSettings(cancelled.id, choice: .dark) == false)
        #expect(session.appearanceSettingsRequest?.id == current.id)
        #expect(session.isBusy)
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(fixture.record == Fixture.initialRecord)
    }

    enum Composition: CaseIterable, Sendable { case model, native }

    @Test(arguments: Composition.allCases)
    func compositionBlocksOpeningAndApprovalWithoutReplaying(_ composition: Composition) throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let session = fixture.session
        let tab = try #require(session.tabs.selectedID)
        let editor = NSTextView(frame: fixture.window.contentLayoutRect)
        fixture.window.contentView = editor
        try #require(fixture.window.makeFirstResponder(editor))

        func beginComposition() throws {
            switch composition {
            case .model:
                session.tabs.setComposing(true, in: tab)
            case .native:
                editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            try #require(session.tabs.isComposing == (composition == .model))
            try #require(session.hasNativeMarkedText == (composition == .native))
        }

        func endComposition() {
            switch composition {
            case .model: session.tabs.setComposing(false, in: tab)
            case .native: editor.unmarkText()
            }
        }

        try beginComposition()
        #expect(session.canRequestAppearanceSettings == false)
        session.requestAppearanceSettings()
        #expect(session.appearanceSettingsRequest == nil)
        #expect(session.isBusy == false)
        endComposition()
        #expect(session.appearanceSettingsRequest == nil)

        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        try beginComposition()
        let marked = editor.markedRange()
        #expect(session.confirmAppearanceSettings(request.id, choice: .dark) == false)
        #expect(editor.markedRange() == marked)
        #expect(session.tabs.isComposing == (composition == .model))
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(fixture.record == Fixture.initialRecord)

        endComposition()
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(fixture.record == Fixture.initialRecord)
    }

    @Test func bothStoreAndWindowAreRequiredToRequestSettings() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.session.window = nil
        let withoutStore = WorkspaceSession(source: "# 原稿")
        withoutStore.window = fixture.window

        for session in [fixture.session, withoutStore] {
            #expect(session.canRequestAppearanceSettings == false)
            session.requestAppearanceSettings()
            #expect(session.appearanceSettingsRequest == nil)
            #expect(session.isBusy == false)
        }
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(fixture.record == Fixture.initialRecord)
    }

    @MainActor
    private struct Fixture {
        static let initialRecord = ["appearance": "light", "unrelated": "keep"]
        let name: String
        let defaults: UserDefaults
        let session: WorkspaceSession
        let window: NSWindow

        init() throws {
            let name = "dev.hazakura.editor.next.test.appearance-settings.\(UUID())"
            self.name = name
            defaults = try #require(UserDefaults(suiteName: name))
            let store = try #require(AppearancePreferenceStore(suiteName: name))
            defaults.setPersistentDomain(Self.initialRecord, forName: name)
            session = WorkspaceSession(source: "# 原稿", appearanceStore: store)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            session.window = window
        }

        var record: [String: String]? { defaults.persistentDomain(forName: name) as? [String: String] }

        func close() {
            window.close()
            defaults.removePersistentDomain(forName: name)
        }
    }
}
