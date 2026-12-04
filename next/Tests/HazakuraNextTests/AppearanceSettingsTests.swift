import AppKit
@testable import HazakuraNext
import HazakuraNextCore
import Observation
import Synchronization
import Testing

@MainActor
struct AppearanceSettingsTests {
    @Test func earlierWritingSettingsKeepTheirValuesAndDoNotOptInToGemma() throws {
        var options = WritingOptions()
        options.automaticBackups = true
        options.tabWidth = 8
        let oldData = try JSONEncoder().encode(options)
        let keys = try #require(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        #expect(keys["gemmaEnabled"] == nil)
        let decoded = try JSONDecoder().decode(WritingOptions.self, from: oldData)
        #expect(decoded.automaticBackups && decoded.tabWidth == 8 && decoded.localAssistEnabled && !decoded.coreAIEnabled)
    }

    @Test func openManuscriptDisclosurePersistsWithoutClosingTabs() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let session = fixture.session
        let selected = session.tabs.selectedID
        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        #expect(session.openDocumentsExpanded)
        session.setOpenDocumentsExpanded(false)
        #expect(!store.openDocumentsExpanded && session.tabs.selectedID == selected)
        session.setOpenDocumentsExpanded(true)
        #expect(store.openDocumentsExpanded && session.tabs.selectedID == selected)
    }

    @Test func writingAndMediaChoicesPersistOnlyOnSave() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let session = fixture.session
        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        session.requestAppearanceSettings()
        let cancelled = try #require(session.appearanceSettingsRequest)
        session.dismissAppearanceSettings(cancelled.id)
        #expect(!store.writingOptions().allowHTTPSImages)
        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        var options = WritingOptions()
        options.allowHTTPSImages = true
        options.livePreview = false
        options.tabWidth = 8
        options.embedImages = false
        #expect(session.confirmAppearanceSettings(request.id, choice: .yakou, readerTextSize: request.initialReaderTextSize,
                    hiddenSidePanes: request.initialHiddenSidePanes, writing: options, showsCurrentPreview: false))
        #expect(session.writingOptions == options)
        #expect(store.writingOptions() == options && store.load() == .yakou)
        #expect(!session.showsSidePane(.preview))
        #expect(fixture.window.appearance?.name == .darkAqua)
    }

    @Test func explicitApprovalAppliesAndPersistsChoiceAndSystemReset() throws {
        var record = ["appearance": "light", "readerTextSize": "large", "unrelated": "keep",
                      "documentsPaneVisibility": "hidden"]
        let fixture = try Fixture(initialRecord: record)
        defer { fixture.close() }
        let session = fixture.session
        try #require(session.canRequestAppearanceSettings)

        session.requestAppearanceSettings()
        let change = try #require(session.appearanceSettingsRequest)
        #expect(change.initialChoice == .light)
        #expect(change.initialReaderTextSize == .large)
        #expect(session.isBusy)
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(fixture.record == record)

        #expect(session.confirmAppearanceSettings(change.id, choice: .dark,
                                                  readerTextSize: change.initialReaderTextSize,
                                                  hiddenSidePanes: change.initialHiddenSidePanes))
        #expect(session.appearanceSettingsRequest == nil)
        #expect(session.isBusy == false)
        #expect(fixture.window.appearance?.name == .darkAqua)
        record["appearance"] = "dark"
        #expect(fixture.record == record)
        #expect(session.confirmAppearanceSettings(change.id, choice: .light,
                                                  readerTextSize: change.initialReaderTextSize,
                                                  hiddenSidePanes: change.initialHiddenSidePanes) == false)

        session.requestAppearanceSettings()
        let reset = try #require(session.appearanceSettingsRequest)
        #expect(reset.initialChoice == .dark)
        #expect(reset.initialReaderTextSize == .large)
        #expect(session.confirmAppearanceSettings(reset.id, choice: .system,
                                                  readerTextSize: reset.initialReaderTextSize,
                                                  hiddenSidePanes: reset.initialHiddenSidePanes))
        #expect(session.appearanceSettingsRequest == nil)
        #expect(session.isBusy == false)
        #expect(fixture.window.appearance == nil)
        record.removeValue(forKey: "appearance")
        #expect(fixture.record == record)
    }

    @Test(arguments: [WorkspaceMenuLanguage.english, .kana])
    func menuLanguageRequiresCurrentSettingsApprovalAndSurvivesReopening(_ language: WorkspaceMenuLanguage) throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let session = fixture.session
        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        let invalidated = Mutex(false)
        withObservationTracking {
            #expect(session.savedMenuLanguage == .japanese)
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        session.requestAppearanceSettings()
        let cancelled = try #require(session.appearanceSettingsRequest)
        #expect(cancelled.initialMenuLanguage == .japanese)
        session.dismissAppearanceSettings(cancelled.id)
        session.requestAppearanceSettings()
        let current = try #require(session.appearanceSettingsRequest)
        #expect(!session.confirmAppearanceSettings(cancelled.id, choice: .dark, readerTextSize: .large,
                                                   hiddenSidePanes: [], menuLanguage: language))
        #expect(fixture.record == Fixture.initialRecord)
        #expect(!invalidated.withLock { $0 })
        #expect(session.confirmAppearanceSettings(current.id, choice: current.initialChoice,
                                                  readerTextSize: current.initialReaderTextSize,
                                                  hiddenSidePanes: current.initialHiddenSidePanes, menuLanguage: language))
        #expect(invalidated.withLock { $0 })
        #expect(session.savedMenuLanguage == language)
        var expected = Fixture.initialRecord
        expected["menuLanguage"] = language.rawValue
        #expect(fixture.record == expected)

        let reopened = WorkspaceSession(source: "別の原稿", appearanceStore: store)
        reopened.window = fixture.window
        reopened.requestAppearanceSettings()
        let reset = try #require(reopened.appearanceSettingsRequest)
        #expect(reset.initialMenuLanguage == language)
        #expect(reopened.confirmAppearanceSettings(reset.id, choice: .system, readerTextSize: .standard,
                                                   hiddenSidePanes: [], menuLanguage: .japanese, resettingPreferences: true))
        #expect(fixture.record == ["unrelated": "keep"])
    }

    @Test(arguments: [WorkspaceMenuLanguage.english, .kana])
    func nativeMenuUsesSavedLabelsWithoutChangingCommandBindings(_ language: WorkspaceMenuLanguage) throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        let delegate = ScratchApplicationDelegate(source: "原稿", appearanceStore: store)
        let original = delegate.makeMainMenu()
        var refreshedMenus: [NSMenu] = []
        let session = WorkspaceSession(source: "原稿", appearanceStore: store,
                                       onMenuLanguageChange: { refreshedMenus.append(delegate.makeMainMenu()) })
        session.window = fixture.window
        session.requestAppearanceSettings()
        let cancelled = try #require(session.appearanceSettingsRequest)
        session.dismissAppearanceSettings(cancelled.id)
        #expect(refreshedMenus.isEmpty)
        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        try #require(session.confirmAppearanceSettings(request.id, choice: request.initialChoice,
            readerTextSize: request.initialReaderTextSize, hiddenSidePanes: request.initialHiddenSidePanes,
            menuLanguage: language))
        try #require(refreshedMenus.count == 1)
        let localized = try #require(refreshedMenus.first)
        let file = try #require(localized.item(withTitle: language == .english ? "File" : "ふぁいる")?.submenu)
        let open = try #require(file.item(withTitle: language == .english ? "Open Read-Only…" : "よみとりせんようでひらく…"))
        #expect(open.keyEquivalent == "o")

        func expectSameBindings(_ before: NSMenu, _ after: NSMenu) throws {
            try #require(before.items.count == after.items.count)
            for (lhs, rhs) in zip(before.items, after.items) {
                #expect(lhs.isSeparatorItem == rhs.isSeparatorItem)
                #expect(lhs.action == rhs.action)
                // AppKit can assign separate internal targets to submenu containers.
                if lhs.submenu == nil && !lhs.isSeparatorItem {
                    #expect(lhs.target === rhs.target, "\(lhs.title) / \(rhs.title)")
                }
                #expect(lhs.tag == rhs.tag)
                #expect(lhs.keyEquivalent == rhs.keyEquivalent)
                #expect(lhs.keyEquivalentModifierMask == rhs.keyEquivalentModifierMask)
                if let submenu = lhs.submenu {
                    try expectSameBindings(submenu, #require(rhs.submenu))
                } else {
                    #expect(rhs.submenu == nil)
                }
            }
        }
        try expectSameBindings(original, localized)
    }

    @Test func unknownMenuLanguageFallsBackWithoutChangingStoredValue() throws {
        var record = Fixture.initialRecord
        record["menuLanguage"] = "future-language"
        let fixture = try Fixture(initialRecord: record)
        defer { fixture.close() }
        let session = fixture.session
        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        #expect(request.initialMenuLanguage == .japanese)
        #expect(session.confirmAppearanceSettings(request.id, choice: .dark, readerTextSize: .standard,
                                                  hiddenSidePanes: [], menuLanguage: .japanese))
        record["appearance"] = "dark"
        #expect(fixture.record == record)
    }

    @Test func readerTextSizePersistsAcrossSessionsAndResetPreservesOtherPreferences() throws {
        var record = Fixture.initialRecord
        record["previewPaneVisibility"] = "hidden"
        let fixture = try Fixture(initialRecord: record)
        defer { fixture.close() }
        let session = fixture.session
        #expect(session.readerTextSizeDefault == .standard)

        session.requestAppearanceSettings()
        let change = try #require(session.appearanceSettingsRequest)
        #expect(change.initialReaderTextSize == .standard)
        #expect(fixture.record == record)
        #expect(session.confirmAppearanceSettings(change.id, choice: .dark, readerTextSize: .large,
                                                  hiddenSidePanes: change.initialHiddenSidePanes))
        #expect(session.readerTextSizeDefault == .large)
        #expect(fixture.window.appearance?.name == .darkAqua)
        record["appearance"] = "dark"
        record["readerTextSize"] = "large"
        #expect(fixture.record == record)

        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        #expect(store.loadReaderTextSize() == .large)
        let reopened = WorkspaceSession(source: "# 別の原稿", appearanceStore: store)
        reopened.window = fixture.window
        reopened.restoreAppearance()
        #expect(reopened.readerTextSizeDefault == .large)
        reopened.requestAppearanceSettings()
        let reset = try #require(reopened.appearanceSettingsRequest)
        #expect(reset.initialChoice == .dark)
        #expect(reset.initialReaderTextSize == .large)
        #expect(reopened.confirmAppearanceSettings(reset.id, choice: reset.initialChoice, readerTextSize: .standard,
                                                   hiddenSidePanes: reset.initialHiddenSidePanes))
        #expect(reopened.readerTextSizeDefault == .standard)
        #expect(store.loadReaderTextSize() == .standard)
        #expect(fixture.window.appearance?.name == .darkAqua)
        record.removeValue(forKey: "readerTextSize")
        #expect(fixture.record == record)
    }

    enum UnrecognizedPreference: CaseIterable, Sendable { case missing, unknownString, wrongType }

    @Test(arguments: UnrecognizedPreference.allCases)
    func unrecognizedReaderTextSizeUsesStandardWithoutRewritingIt(_ input: UnrecognizedPreference) throws {
        var record: [String: Any] = Fixture.initialRecord
        switch input {
        case .missing: break
        case .unknownString: record["readerTextSize"] = "future-size"
        case .wrongType: record["readerTextSize"] = Data("large".utf8)
        }
        let fixture = try Fixture(initialRecord: record)
        defer { fixture.close() }
        let session = fixture.session
        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        #expect(store.loadReaderTextSize() == .standard)
        #expect(session.readerTextSizeDefault == .standard)
        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        #expect(request.initialReaderTextSize == .standard)
        #expect(fixture.rawRecord == NSDictionary(dictionary: record))

        #expect(session.confirmAppearanceSettings(request.id, choice: .dark,
                                                  readerTextSize: request.initialReaderTextSize,
                                                  hiddenSidePanes: request.initialHiddenSidePanes))
        record["appearance"] = "dark"
        #expect(fixture.rawRecord == NSDictionary(dictionary: record))
    }

    @Test func changingOnlyReaderTextSizePreservesUnrecognizedAppearance() throws {
        let fixture = try Fixture(initialRecord: ["appearance": "future-appearance", "unrelated": "keep"])
        defer { fixture.close() }
        let session = fixture.session
        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        #expect(request.initialChoice == .system)
        #expect(request.initialReaderTextSize == .standard)

        #expect(session.confirmAppearanceSettings(request.id, choice: request.initialChoice, readerTextSize: .large,
                                                  hiddenSidePanes: request.initialHiddenSidePanes))
        #expect(fixture.window.appearance == nil)
        #expect(session.readerTextSizeDefault == .large)
        #expect(fixture.record == ["appearance": "future-appearance", "readerTextSize": "large", "unrelated": "keep"])
    }

    @Test func paneDefaultsSeedFromStorageAndApplyOnlyToNewSessions() throws {
        var record = Fixture.initialRecord
        record["readerTextSize"] = "large"
        let fixture = try Fixture(initialRecord: record)
        defer { fixture.close() }
        let session = fixture.session
        try #require(session.showsSidePane(.documents))
        try #require(session.showsSidePane(.preview))

        session.toggleSidePane(.documents)
        try #require(session.showsSidePane(.documents) == false)
        #expect(session.workspacePaneLayout(width: 700).previewWidth != nil)
        #expect(session.workspacePaneLayout(width: 639).previewWidth == nil)
        #expect(fixture.record == record)

        session.requestAppearanceSettings()
        let change = try #require(session.appearanceSettingsRequest)
        #expect(change.initialHiddenSidePanes.isEmpty)
        try #require(session.confirmAppearanceSettings(change.id, choice: change.initialChoice,
                                                        readerTextSize: change.initialReaderTextSize,
                                                        hiddenSidePanes: [.documents, .preview]))
        record["documentsPaneVisibility"] = "hidden"
        record["previewPaneVisibility"] = "hidden"
        #expect(fixture.record == record)
        #expect(session.showsSidePane(.documents) == false)
        #expect(session.workspacePaneLayout(width: 900).previewWidth != nil)

        session.requestAppearanceSettings()
        let next = try #require(session.appearanceSettingsRequest)
        #expect(next.initialHiddenSidePanes == [.documents, .preview])

        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        let reopened = WorkspaceSession(source: "# 別の原稿", appearanceStore: store)
        #expect(reopened.showsSidePane(.documents) == false)
        #expect(reopened.showsSidePane(.preview) == false)
    }

    @Test(arguments: WorkspaceSession.SidePane.allCases)
    func resettingOnePaneDefaultRemovesOnlyItsKey(_ pane: WorkspaceSession.SidePane) throws {
        var record = ["appearance": "light", "readerTextSize": "large", "unrelated": "keep",
                      "documentsPaneVisibility": "hidden", "previewPaneVisibility": "hidden"]
        let fixture = try Fixture(initialRecord: record)
        defer { fixture.close() }
        let session = fixture.session
        session.requestAppearanceSettings()
        let reset = try #require(session.appearanceSettingsRequest)
        let otherPane: WorkspaceSession.SidePane = pane == .documents ? .preview : .documents
        #expect(reset.initialHiddenSidePanes == [.documents, .preview])

        #expect(session.confirmAppearanceSettings(reset.id, choice: reset.initialChoice,
                                                  readerTextSize: reset.initialReaderTextSize,
                                                  hiddenSidePanes: [otherPane]))
        record.removeValue(forKey: pane == .documents ? "documentsPaneVisibility" : "previewPaneVisibility")
        #expect(fixture.record == record)
        #expect(session.showsSidePane(pane) == false)

        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        let reopened = WorkspaceSession(source: "# 別の原稿", appearanceStore: store)
        #expect(reopened.showsSidePane(pane))
        #expect(reopened.showsSidePane(otherPane) == false)
    }

    @Test(arguments: UnrecognizedPreference.allCases, WorkspaceSession.SidePane.allCases)
    func unrecognizedPaneDefaultsAutoShowAndPreserveTheUnchangedKey(
        _ input: UnrecognizedPreference, _ pane: WorkspaceSession.SidePane
    ) throws {
        var record: [String: Any] = Fixture.initialRecord
        for key in ["documentsPaneVisibility", "previewPaneVisibility"] {
            switch input {
            case .missing: break
            case .unknownString: record[key] = "Hidden"
            case .wrongType: record[key] = Data("hidden".utf8)
            }
        }
        let fixture = try Fixture(initialRecord: record)
        defer { fixture.close() }
        let session = fixture.session
        #expect(session.showsSidePane(.documents))
        #expect(session.showsSidePane(.preview))
        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        #expect(request.initialHiddenSidePanes.isEmpty)
        #expect(fixture.rawRecord == NSDictionary(dictionary: record))

        #expect(session.confirmAppearanceSettings(request.id, choice: request.initialChoice,
                                                  readerTextSize: request.initialReaderTextSize,
                                                  hiddenSidePanes: [pane]))
        record[pane == .documents ? "documentsPaneVisibility" : "previewPaneVisibility"] = "hidden"
        #expect(fixture.rawRecord == NSDictionary(dictionary: record))
    }

    @Test(arguments: [false, true])
    func explicitResetClearsOnlyPresentationKeys(_ unrecognizedValues: Bool) throws {
        let fixture = try Fixture(initialRecord: [
            "appearance": unrecognizedValues ? "future-appearance" : "dark",
            "readerTextSize": unrecognizedValues ? "future-size" : "large",
            "documentsPaneVisibility": unrecognizedValues ? "future-visibility" : "hidden",
            "previewPaneVisibility": unrecognizedValues ? "future-visibility" : "hidden",
            "unrelated": "keep",
        ])
        defer { fixture.close() }
        let session = fixture.session
        let documentID = try #require(session.tabs.selectedID)
        let originalSource = session.tabs.selectedTab?.document.source
        let documentsWereVisible = session.showsSidePane(.documents)
        let previewWasVisible = session.showsSidePane(.preview)
        let originalRecord = fixture.rawRecord
        session.requestAppearanceSettings()
        let cancelled = try #require(session.appearanceSettingsRequest)
        session.dismissAppearanceSettings(cancelled.id)
        session.requestAppearanceSettings()
        let request = try #require(session.appearanceSettingsRequest)
        #expect(!session.confirmAppearanceSettings(cancelled.id, choice: .system, readerTextSize: .standard,
                                                   hiddenSidePanes: [], resettingPreferences: true))
        #expect(fixture.rawRecord == originalRecord)
        #expect(session.appearanceSettingsRequest?.id == request.id)

        session.tabs.setComposing(true, in: documentID)
        #expect(!session.confirmAppearanceSettings(request.id, choice: .system, readerTextSize: .standard,
                                                   hiddenSidePanes: [], resettingPreferences: true))
        #expect(fixture.rawRecord == originalRecord)
        session.tabs.setComposing(false, in: documentID)
        try #require(session.confirmAppearanceSettings(request.id, choice: .system, readerTextSize: .standard,
                                                        hiddenSidePanes: [], resettingPreferences: true))
        #expect(fixture.record == ["unrelated": "keep"])
        #expect(fixture.window.appearance == nil)
        #expect(session.readerTextSizeDefault == .standard)
        #expect(session.showsSidePane(.documents) == documentsWereVisible)
        #expect(session.showsSidePane(.preview) == previewWasVisible)
        #expect(session.tabs.selectedID == documentID)
        #expect(session.tabs.selectedTab?.document.source == originalSource)
        #expect(session.tabs.selectedTab?.document.revision == 0)

        let store = try #require(AppearancePreferenceStore(suiteName: fixture.name))
        let reopened = WorkspaceSession(source: "# 別の原稿", appearanceStore: store)
        #expect(store.load() == .system)
        #expect(reopened.readerTextSizeDefault == .standard)
        #expect(reopened.showsSidePane(.documents))
        #expect(reopened.showsSidePane(.preview))
    }

    @Test func cancellationLeavesChoiceUntouchedAndExpiresOnlyItsOwnRequest() throws {
        var record = Fixture.initialRecord
        record["documentsPaneVisibility"] = "hidden"
        let fixture = try Fixture(initialRecord: record)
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
        #expect(session.readerTextSizeDefault == .standard)
        #expect(fixture.record == record)

        session.requestAppearanceSettings()
        let current = try #require(session.appearanceSettingsRequest)
        try #require(current.id != cancelled.id)
        #expect(current.initialReaderTextSize == .standard)
        #expect(current.initialHiddenSidePanes == [.documents])
        session.dismissAppearanceSettings(cancelled.id)
        #expect(session.confirmAppearanceSettings(cancelled.id, choice: .dark, readerTextSize: .large,
                                                  hiddenSidePanes: [.preview]) == false)
        #expect(session.appearanceSettingsRequest?.id == current.id)
        #expect(session.isBusy)
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(session.readerTextSizeDefault == .standard)
        #expect(session.showsSidePane(.documents) == false)
        #expect(session.showsSidePane(.preview))
        #expect(fixture.record == record)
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
        #expect(session.confirmAppearanceSettings(request.id, choice: .dark, readerTextSize: .large,
                                                  hiddenSidePanes: [.documents, .preview]) == false)
        #expect(editor.markedRange() == marked)
        #expect(session.tabs.isComposing == (composition == .model))
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(session.readerTextSizeDefault == .standard)
        #expect(fixture.record == Fixture.initialRecord)

        endComposition()
        #expect(fixture.window.appearance?.name == .aqua)
        #expect(session.readerTextSizeDefault == .standard)
        #expect(session.showsSidePane(.documents))
        #expect(session.showsSidePane(.preview))
        #expect(fixture.record == Fixture.initialRecord)
    }

    @Test func bothStoreAndWindowAreRequiredToRequestSettings() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.session.window = nil
        let withoutStore = WorkspaceSession(source: "# 原稿")
        withoutStore.window = fixture.window
        #expect(withoutStore.readerTextSizeDefault == .standard)

        for session in [fixture.session, withoutStore] {
            #expect(session.canRequestAppearanceSettings == false)
            session.requestAppearanceSettings()
            #expect(session.appearanceSettingsRequest == nil)
            #expect(session.isBusy == false)
        }
        #expect(withoutStore.showsSidePane(.documents))
        #expect(withoutStore.showsSidePane(.preview))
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

        init(initialRecord: [String: Any] = Fixture.initialRecord) throws {
            let name = "dev.hazakura.editor.next.test.appearance-settings.\(UUID())"
            self.name = name
            defaults = try #require(UserDefaults(suiteName: name))
            let store = try #require(AppearancePreferenceStore(suiteName: name))
            defaults.setPersistentDomain(initialRecord, forName: name)
            session = WorkspaceSession(source: "# 原稿", appearanceStore: store)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            session.window = window
            session.restoreAppearance()
        }

        var record: [String: String]? { defaults.persistentDomain(forName: name) as? [String: String] }
        var rawRecord: NSDictionary { NSDictionary(dictionary: defaults.persistentDomain(forName: name) ?? [:]) }

        func close() {
            window.close()
            defaults.removePersistentDomain(forName: name)
        }
    }
}
