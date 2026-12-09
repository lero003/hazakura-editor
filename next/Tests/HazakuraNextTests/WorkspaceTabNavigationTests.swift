import AppKit
import Darwin
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspaceTabNavigationTests {
    @Test func ordinaryCompositionKeepsTheWorkspaceBannerAndSelectedDraftStable() throws {
        let session = WorkspaceSession(source: "日本語の原稿")
        let id = try #require(session.tabs.selectedID)
        let before = ScratchWorkspaceView(session: session).banner
        session.tabs.setComposing(true, in: id)
        #expect(ScratchWorkspaceView(session: session).banner == before)
        session.newTab()
        #expect(session.tabs.selectedID == id)
        session.tabs.setComposing(false, in: id)
        #expect(ScratchWorkspaceView(session: session).banner == before)
    }

    @Test(arguments: [(WorkspaceMenuLanguage.japanese, "、未保存の変更あり"),
                      (.english, ", Unsaved changes"), (.kana, "、みほぞんのへんこうあり")])
    func anInactiveModifiedTabKeepsItsUnsavedAccessibilityLabel(language: WorkspaceMenuLanguage, suffix: String) throws {
        let session = WorkspaceSession(source: "はじめの原稿")
        let first = try #require(session.tabs.selectedTab)
        let name = session.tabDisplayTitle(for: first, in: language)
        #expect(WorkspaceSession.tabAccessibilityLabel(for: first, title: name, in: language) == name)
        session.applyCommittedSource("未保存の追記", to: first.id)
        session.newTab()
        let modified = try #require(session.tabs.tabs.first(where: { $0.id == first.id }))
        let active = try #require(session.tabs.selectedTab)
        try #require(active.id != modified.id)
        #expect(WorkspaceSession.tabAccessibilityLabel(for: modified, title: name, in: language) == name + suffix)
        let activeName = session.tabDisplayTitle(for: active, in: language)
        #expect(WorkspaceSession.tabAccessibilityLabel(for: active, title: activeName, in: language) == activeName)
    }

    @Test(arguments: [true, false])
    func sameNameEditableTabsUseTheirParentsOrStableNumbers(distinctParents: Bool) async throws {
        let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let rootPath = try #require(canonical)
        defer { free(rootPath) }
        let root = URL(filePath: String(cString: rootPath), directoryHint: .isDirectory)
            .appending(path: "hazakura-tab-labels-\(UUID())", directoryHint: .isDirectory)
        let left = root.appending(path: "企画A/章", directoryHint: .isDirectory)
        let right = root.appending(path: distinctParents ? "企画B/資料" : "企画B/章", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in [left, right] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("合成原稿".utf8).write(to: folder.appending(path: "同名.md"))
        }
        let recovery = RecoveryCheckpointQueue(backend: .init(checkpoint: { _ in }, candidates: { [] }, discardConfirmed: { _ in }))
        let session = WorkspaceSession(source: "未命名", recovery: recovery)
        var opened: [ScratchTabs.Tab] = []
        for folder in [left, right] {
            session.requestOpenForEditing()
            let request = try #require(session.openRequest)
            let file = folder.appending(path: "同名.md")
            await session.openSelectedFileForEditing(request) { _ in SelectedOpenAccess(url: file) }
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.originalSaveBaseline?.name == "同名.md")
            opened.append(tab)
            if opened.count == 1 { #expect(session.tabQualifier(for: tab, in: .japanese) == nil) }
        }
        let expected = distinctParents ? ["章/", "資料/"] : opened.map { "タブ \($0.number)" }
        #expect(opened.compactMap { session.tabQualifier(for: $0, in: .japanese) } == expected)
        let before = session.tabs.tabs.map(\.id)
        session.selectTab(opened[0].id)
        #expect(opened.compactMap { session.tabQualifier(for: $0, in: .japanese) } == expected)
        #expect(session.tabs.tabs.map(\.id) == before)
        #expect(session.tabs.tabs.allSatisfy { !$0.isDirty })
        session.selectTab(opened[1].id)
        session.requestTabClose()
        #expect(session.prepareTabClose() == nil)
        #expect(!session.tabs.tabs.contains(where: { $0.id == opened[1].id }))
        #expect(session.tabQualifier(for: opened[0], in: .japanese) == nil)
    }

    @Test func sameNameReadOnlyTabsUseLocalizedNumbersWithoutAPath() async throws {
        let base = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let path = try #require(base)
        defer { free(path) }
        let directory = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appending(path: "hazakura-tab-labels-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "note.txt")
        try Data("合成原稿".utf8).write(to: file)
        let snapshot = try await SelectedTextFile.read(from: file)
        let session = WorkspaceSession(source: "")
        session.tabs.openReadOnly(snapshot)
        session.tabs.openReadOnly(snapshot)
        let references = session.tabs.tabs.filter(\.isReadOnly)
        try #require(references.count == 2)
        #expect(references.compactMap { session.tabQualifier(for: $0, in: .english) } == references.map { "Tab \($0.number)" })
        #expect(references.compactMap { session.tabQualifier(for: $0, in: .kana) } == references.map { "たぶ \($0.number)" })
        let labels = references.map { tab in
            let name = session.tabDisplayTitle(for: tab, in: .english)
            return WorkspaceSession.tabAccessibilityLabel(for: tab, title: name, in: .english)
        }
        #expect(labels == references.map { "note.txt (Tab \($0.number)), Read-only" })
    }

    @Test func cyclesInBothDirectionsWithoutChangingDraftsEvenInZenMode() throws {
        let session = WorkspaceSession(source: "# 原稿")
        let first = try #require(session.tabs.selectedID)
        session.applyCommittedSource("か\u{3099}\r\n🌸", to: first)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.applyCommittedSource("# 二番目\n", to: second)
        session.newTab()
        let third = try #require(session.tabs.selectedID)
        let ids = [first, second, third]
        let drafts = session.tabs.recoveryDrafts
        let revisions = session.tabs.tabs.map(\.document.revision)
        let sources = session.tabs.tabs.map { Data($0.document.source.utf8) }
        session.toggleZenMode()
        try #require(session.isZenMode)

        for id in ids {
            #expect(session.canCycleTabs)
            session.cycleTab(.next)
            #expect(session.tabs.selectedID == id)
        }
        for id in [second, first, third] {
            session.cycleTab(.previous)
            #expect(session.tabs.selectedID == id)
        }
        #expect(session.isZenMode)
        #expect(session.tabs.tabs.map(\.id) == ids)
        #expect(session.tabs.tabs.map(\.document.revision) == revisions)
        #expect(session.tabs.tabs.map { Data($0.document.source.utf8) } == sources)
        #expect(session.tabs.recoveryDrafts == drafts)

        try #require(session.tabs.requestCloseSelected() == .closed)
        session.cycleTab(.next)
        #expect(session.tabs.selectedID == first)
        session.cycleTab(.previous)
        #expect(session.tabs.selectedID == second)
    }

    @Test func zeroOrOneTabCannotCycleOrReorder() throws {
        let session = WorkspaceSession(source: "原稿")
        let first = try #require(session.tabs.selectedID)
        #expect(!session.canCycleTabs)
        #expect(session.canReorderTabs == false)
        session.cycleTab(.next)
        #expect(session.tabs.selectedID == first)
        try #require(session.tabs.requestCloseSelected() == .closed)
        #expect(!session.canCycleTabs)
        #expect(session.canReorderTabs == false)
        session.cycleTab(.previous)
        #expect(session.tabs.selectedID == nil)
    }

    @Test func modelCompositionAndExclusiveOperationsBlockTabSelectionAndClose() throws {
        let session = WorkspaceSession(source: "一番目")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        try #require(first != second)
        session.tabs.setComposing(true, in: second)
        expectBlocked(session, current: second, target: first)
        #expect(session.tabs.isComposing)
        session.tabs.setComposing(false, in: second)
        session.requestMarkdownPreview()
        let preview = try #require(session.markdownPreview)
        expectBlocked(session, current: second, target: first)
        session.dismissMarkdownPreview(preview.id)
        #expect(session.canCycleTabs)
        session.selectTab(first)
        #expect(session.tabs.selectedID == first)
    }

    @Test func endingASheetRequestMakesTheTabBarAvailableWithoutBypassingNativeGuards() throws {
        let session = WorkspaceSession(source: "一番目")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { window.close(); sheet.close() }
        session.window = window
        let editor = try installTextView(in: window)

        session.requestMarkdownPreview()
        let preview = try #require(session.markdownPreview)
        #expect(!session.canOfferTabBarActions)
        // SwiftUI can update between the model releasing its request and AppKit ending the sheet.
        window.simulatedSheet = sheet
        session.dismissMarkdownPreview(preview.id)
        try #require(!session.isBusy && window.attachedSheet === sheet)
        #expect(session.canOfferTabBarActions)
        expectBlocked(session, current: second, target: first)
        session.newTab()
        session.requestOpen()
        session.requestSaveCopy()
        session.requestMarkdownPreview()
        #expect(session.tabs.tabs.map(\.id) == [first, second])
        #expect(session.openRequest == nil && session.saveCopyRequest == nil && session.markdownPreview == nil)

        window.simulatedSheet = nil
        markText(in: editor)
        try #require(editor.hasMarkedText() && !session.tabs.isComposing)
        #expect(session.canOfferTabBarActions)
        expectBlocked(session, current: second, target: first)
        session.tabs.setComposing(true, in: second)
        #expect(!session.canOfferTabBarActions)
        editor.unmarkText()
        session.tabs.setComposing(false, in: second)
        #expect(session.canOfferTabBarActions)
        #expect(session.tabs.selectedID == second)
        session.selectTab(first)
        #expect(session.tabs.selectedID == first)
        session.requestMarkdownPreview()
        #expect(session.markdownPreview?.documentID == first)
    }

    private final class SheetStateWindow: NSWindow {
        var simulatedSheet: NSWindow?
        var reportsActive = false
        override var attachedSheet: NSWindow? { simulatedSheet }
        override var isKeyWindow: Bool { reportsActive || super.isKeyWindow }
        override var isVisible: Bool { reportsActive || super.isVisible }
    }

    @Test func nativeMarkedTextBlocksSelectionEvenBeforeModelNotification() throws {
        let session = WorkspaceSession(source: "一番目")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        session.window = window
        let view = try installTextView(in: window)
        markText(in: view)
        try #require(view.hasMarkedText())
        try #require(!session.tabs.isComposing)
        expectBlocked(session, current: second, target: first)
        #expect(!session.canAddTab)
        session.newTab()
        #expect(session.tabs.tabs.map(\.id) == [first, second])
        session.requestOpen()
        #expect(session.openRequest == nil)
        #expect(view.hasMarkedText())
        #expect(window.firstResponder === view)
        view.unmarkText()
        #expect(session.canCycleTabs)
        session.cycleTab(.next)
        #expect(session.tabs.selectedID == first)
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func openingWithAnExplicitEncodingIsReadOnlyAndDoesNotChangeTheNextOpen(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        let url = try makeOpenFixtureURL()
        let bytes = Data(encoding == .shiftJIS ? [0x93, 0xFA, 0x0D, 0x0A] : [0xC6, 0xFC, 0x0D, 0x0A])
        try bytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = WorkspaceSession(source: "未編集")
        let draft = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の原稿", to: draft)
        let drafts = session.tabs.recoveryDrafts

        session.requestOpen(legacyEncoding: encoding)
        let cancelled = try #require(session.openRequest)
        await session.openSelectedFile(cancelled) { choice in
            try #require(session.beginOpenRead(cancelled))
            let snapshot = try await SelectedTextFile.read(from: url, legacyEncoding: #require(choice))
            session.cancelOpenRead(cancelled)
            return snapshot
        }
        #expect(session.tabs.tabs.map(\.id) == [draft] && session.tabs.selectedID == draft)
        #expect(session.tabs.recoveryDrafts == drafts && session.fileNotice == nil && !session.isBusy)

        session.requestOpen(legacyEncoding: encoding)
        let request = try #require(session.openRequest)
        await session.openSelectedFile(request) { choice in
            try #require(session.beginOpenRead(request))
            return try await SelectedTextFile.read(from: url, legacyEncoding: #require(choice))
        }
        let opened = try #require(session.tabs.selectedTab)
        #expect(opened.id != draft && opened.isReadOnly)
        #expect(opened.document.source.utf8.elementsEqual("日\r\n".utf8))
        #expect(opened.selectedFile?.format.encoding == .legacyJapanese(encoding))
        #expect(opened.selectedFile?.originalBytes == bytes)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.openRequest == nil && !session.isBusy)

        session.requestOpen()
        let ordinary = try #require(session.openRequest)
        await session.openSelectedFile(request) { _ in
            Issue.record("A stale request must not read using its previous encoding.")
            return nil
        }
        await session.openSelectedFile(ordinary) { choice in
            #expect(choice == nil)
            try #require(session.beginOpenRead(ordinary))
            return try await SelectedTextFile.read(from: url)
        }
        #expect(session.fileNotice?.contains("文字コードが不正") == true)
        #expect(session.tabs.tabs.map(\.id) == [draft, opened.id])
        #expect(session.tabs.selectedID == opened.id)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test(arguments: [WorkspaceMenuLanguage.english, .kana], [false, true])
    func fileReadFailureUsesTheLanguageAtRequestTime(_ language: WorkspaceMenuLanguage, reopening: Bool) async throws {
        let domain = "dev.hazakura.open-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let url = try makeOpenFixtureURL()
        let bytes = Data("原文\r\n".utf8)
        try bytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = WorkspaceSession(source: "原稿", appearanceStore: store)
        session.applyCommittedSource("未保存", to: try #require(session.tabs.selectedID))
        if reopening {
            session.tabs.openReadOnly(try await SelectedTextFile.read(from: url))
            session.requestReopenSelectedFile(legacyEncoding: .shiftJIS)
        } else {
            session.requestOpen()
        }
        let id = try #require(session.openRequest)
        let selected = session.tabs.selectedID
        let tabs = session.tabs.tabs.map(\.id)
        let drafts = session.tabs.recoveryDrafts
        store.saveMenuLanguage(.japanese)
        await session.openSelectedFile(id) { encoding in
            #expect(encoding == (reopening ? .shiftJIS : nil))
            #expect(session.openOperationLanguage == language)
            try #require(session.beginOpenRead(id))
            throw SelectedTextFile.ReadError.changedWhileReading
        }
        let expected = switch (language, reopening) {
        case (.english, false): "Could not open the file. The file changed while it was being read. Select it again."
        case (.english, true): "Could not reopen the file. The file changed while it was being read. Select it again."
        case (.kana, false): "ひらけませんでした。よみこみちゅうにふぁいるがかわりました。もういちどえらんでください。"
        case (.kana, true): "よみなおせませんでした。よみこみちゅうにふぁいるがかわりました。もういちどえらんでください。"
        case (.japanese, _): ""
        }
        #expect(session.fileNotice == expected)
        #expect(session.openOperationLanguage == nil && !session.isBusy)
        #expect(session.tabs.tabs.map(\.id) == tabs && session.tabs.selectedID == selected)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func reopeningAnUnchangedReadOnlyFileReplacesOnlyThatTabEvenAtCapacity() async throws {
        let url = try makeOpenFixtureURL()
        let bytes = Data([0xC2, 0xB6]) // UTF-8 ¶, Shift-JIS ﾂｶ
        try bytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = WorkspaceSession(source: "原稿")
        let draft = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存", to: draft)
        let original = try await SelectedTextFile.read(from: url)
        let opened = session.tabs.openReadOnly(original)
        let oldID = try #require(opened)
        let oldNumber = try #require(session.tabs.selectedTab).number
        while session.tabs.canCreateTab { session.newTab() }
        session.selectTab(oldID)
        let oldIDs = session.tabs.tabs.map(\.id)
        let recovery = session.tabs.recoveryDrafts
        #expect(!session.canAddTab && session.canReopenSelectedFile)
        session.requestReopenSelectedFile(legacyEncoding: .shiftJIS)
        let id = try #require(session.openRequest)
        await session.openSelectedFile(id) { encoding in
            #expect(encoding == .shiftJIS)
            try #require(session.beginOpenRead(id))
            return try await SelectedTextFile.read(from: url, legacyEncoding: #require(encoding))
        }
        let reopened = try #require(session.tabs.selectedTab)
        #expect(reopened.id != oldID && reopened.number == oldNumber && reopened.isReadOnly)
        #expect(reopened.document.source == "ﾂｶ")
        #expect(reopened.selectedFile?.format.encoding == .legacyJapanese(.shiftJIS))
        #expect(session.tabs.tabs.map(\.id) == oldIDs.map { $0 == oldID ? reopened.id : $0 })
        #expect(session.tabs.recoveryDrafts == recovery && !session.isBusy)
        #expect(try Data(contentsOf: url) == bytes)

        session.requestReopenSelectedFile(legacyEncoding: nil)
        let retry = try #require(session.openRequest)
        await session.openSelectedFile(retry) { encoding in
            #expect(encoding == nil)
            try #require(session.beginOpenRead(retry))
            return try await SelectedTextFile.read(from: url)
        }
        let unicode = try #require(session.tabs.selectedTab)
        #expect(unicode.id != reopened.id && unicode.number == oldNumber && unicode.isReadOnly)
        #expect(unicode.document.source == "¶" && unicode.selectedFile?.format.encoding == .utf8)
        #expect(session.tabs.tabs.map(\.id) == oldIDs.map { $0 == oldID ? unicode.id : $0 })
        #expect(session.tabs.recoveryDrafts == recovery && !session.isBusy)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func reopeningWithAnOverlongDecodedParagraphLeavesTheOriginalTabAndDraftUntouched() async throws {
        let url = try makeOpenFixtureURL()
        // C2 B6 decodes as ¶ in UTF-8 (2 bytes), or ﾂｶ in Shift-JIS (6 bytes in UTF-8).
        let originalBytes = Data(String(repeating: "¶", count: (EditorSourceAdmission.maximumParagraphBytes / 6) + 1).utf8)
        try originalBytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = WorkspaceSession(source: "原稿")
        let draft = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存", to: draft)
        session.requestOpen()
        let open = try #require(session.openRequest)
        await session.openSelectedFile(open) { _ in try await SelectedTextFile.read(from: url) }
        let original = try #require(session.tabs.selectedTab)
        try #require(original.isReadOnly)
        let drafts = session.tabs.recoveryDrafts

        session.requestReopenSelectedFile(legacyEncoding: .shiftJIS)
        let reopen = try #require(session.openRequest)
        await session.openSelectedFile(reopen) { encoding in
            try #require(session.beginOpenRead(reopen))
            return try await SelectedTextFile.read(from: url, legacyEncoding: #require(encoding))
        }
        #expect(session.fileNotice?.contains("1 MiB") == true)
        #expect(session.tabs.selectedID == original.id)
        #expect(session.tabs.selectedTab?.document.source == original.document.source)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(!session.isBusy)
        #expect(try Data(contentsOf: url) == originalBytes)
    }

    enum ReopenFailure: CaseIterable {
        case differentFile, modified, decoder, pickerCancelled, readCancelled, wrongResult, selectionChanged
    }

    @Test(arguments: ReopenFailure.allCases)
    func reopeningFailureLeavesTheReadOnlySnapshotAndDraftUntouched(_ failure: ReopenFailure) async throws {
        let url = try makeOpenFixtureURL()
        let other = try makeOpenFixtureURL()
        let bytes = Data([0xC2, 0xB6])
        let originalBytes = failure == .decoder ? Data([0xFF, 0xFE, 0x41, 0x00]) : bytes
        try originalBytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        try originalBytes.write(to: other, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: other) }
        let session = WorkspaceSession(source: "原稿")
        let draft = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存", to: draft)
        #expect(!session.canReopenSelectedFile)
        session.requestReopenSelectedFile(legacyEncoding: nil)
        #expect(session.openRequest == nil)
        let baseline = try await SelectedTextFile.read(from: url)
        let opened = session.tabs.openReadOnly(baseline)
        let oldID = try #require(opened)
        let recovery = session.tabs.recoveryDrafts
        let modifiedBytes = Data([0x93, 0xFA, 0x0A])
        if failure == .modified { try modifiedBytes.write(to: url) }

        session.requestReopenSelectedFile(legacyEncoding: .shiftJIS)
        let id = try #require(session.openRequest)
        await session.openSelectedFile(id) { choice in
            if failure == .pickerCancelled { return nil }
            try #require(session.beginOpenRead(id))
            if failure == .wrongResult { return baseline }
            let result = try await SelectedTextFile.read(from: failure == .differentFile ? other : url,
                                                         legacyEncoding: #require(choice))
            if failure == .readCancelled { session.cancelOpenRead(id) }
            if failure == .selectionChanged {
                let selected = session.tabs.select(draft)
                try #require(selected)
            }
            return result
        }
        let oldTab = try #require(session.tabs.tabs.last)
        #expect(oldTab.id == oldID && oldTab.isReadOnly && oldTab.document.source == baseline.source)
        #expect(oldTab.selectedFile?.originalBytes == originalBytes)
        #expect(oldTab.selectedFile?.format.encoding == baseline.format.encoding)
        #expect(session.tabs.tabs.map(\.id) == [draft, oldID] && session.tabs.recoveryDrafts == recovery)
        #expect(session.tabs.selectedID == (failure == .selectionChanged ? draft : oldID))
        #expect(!session.isBusy && session.openRequest == nil)
        let cancelled = failure == .pickerCancelled || failure == .readCancelled
        #expect((session.fileNotice != nil) == !cancelled)
        #expect(try Data(contentsOf: url) == (failure == .modified ? modifiedBytes : originalBytes))
    }

    @Test func originalComparisonDoesNotRedecodeAnExplicitlyOpenedLegacyCopyAsUTF8() async throws {
        let url = try makeOpenFixtureURL()
        // These bytes mean different text in Shift-JIS and UTF-8.
        try Data([0xC2, 0xB6]).write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = WorkspaceSession(source: "原稿")
        session.requestOpen(legacyEncoding: .shiftJIS)
        let request = try #require(session.openRequest)
        await session.openSelectedFile(request) { choice in
            try #require(session.beginOpenRead(request))
            return try await SelectedTextFile.read(from: url, legacyEncoding: #require(choice))
        }
        try #require(session.tabs.selectedTab?.isReadOnly == true)
        session.makeEditableCopy()
        let copy = try #require(session.tabs.selectedTab)
        try #require(copy.copyOrigin?.format.encoding == .legacyJapanese(.shiftJIS))
        #expect(copy.document.source == "ﾂｶ")
        #expect(session.canOfferOriginalComparison && session.canCompareOriginal)
        session.workspacePreviewLayoutChanged(width: 900)
        session.requestOriginalComparison(fromPane: try #require(session.markdownPreviewRevision))
        let comparisonID = try #require(session.comparisonRequestID)
        await session.readOriginalComparison(comparisonID) { encoding in
            #expect(encoding == .shiftJIS)
            return try await SelectedTextFile.read(from: url, legacyEncoding: #require(encoding))
        }
        let comparison = try #require(session.paneComparisonReport).comparison
        #expect(comparison.diskStatus == .unchanged)
        #expect(comparison.disk.format.encoding == .legacyJapanese(.shiftJIS))
        #expect(comparison.draftByteStatus == .compared(matchesBaseline: true, matchesDisk: true))
        let pair = ComparisonLineDiffPair.baselineToDisk.sources(in: comparison)
        #expect(try await LineDiff.compare(before: pair.before, after: pair.after) == .identical)
        #expect(session.canSaveCopy && session.tabs.selectedID == copy.id)
        #expect(try Data(contentsOf: url) == Data([0xC2, 0xB6]))
    }

    @Test func aDuplicateOpenCallbackCannotConsumeTheInFlightRequest() async throws {
        let session = WorkspaceSession(source: "原稿")
        let selected = try #require(session.tabs.selectedID)
        session.requestOpen()
        let request = try #require(session.openRequest)

        await session.openSelectedFile(request) { _ in
            await session.openSelectedFile(request) { _ in
                Issue.record("The duplicate must not start a picker or read.")
                return nil
            }
            #expect(session.openRequest == request)
            #expect(session.isBusy)
            // The original callback, not the duplicate, publishes the read failure.
            throw SelectedTextFile.ReadError.tooLarge
        }

        #expect(session.openRequest == nil)
        #expect(!session.isBusy)
        #expect(session.fileNotice == "開けませんでした。10 MiB以下のテキストを選んでください。")
        #expect(session.tabs.tabs.map(\.id) == [selected])
    }

    @Test(arguments: [false, true])
    func cancellingASelectedReadKeepsTheOriginalTabUntilTheReaderReturns(_ returnsFile: Bool) async throws {
        let domain = "dev.hazakura.open-cancel-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(.english)
        let url = try makeOpenFixtureURL()
        try Data("選択した原稿\r\n".utf8).write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let snapshot = try await SelectedTextFile.read(from: url)
        let session = WorkspaceSession(source: "原稿", appearanceStore: store)
        let selected = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の確定原稿", to: selected)
        let drafts = session.tabs.recoveryDrafts
        session.requestOpen()
        let id = try #require(session.openRequest)
        #expect(session.cancellableOpenReadID == nil)
        session.cancelOpenRead(id)
        #expect(session.openRequest == id)

        await session.openSelectedFile(id) { _ in
            #expect(session.cancellableOpenReadID == nil)
            #expect(!session.beginOpenRead(UUID()))
            try #require(session.beginOpenRead(id))
            #expect(session.cancellableOpenReadID == id)
            session.cancelOpenRead(UUID())
            #expect(session.cancellableOpenReadID == id)
            store.saveMenuLanguage(.kana)
            session.cancelOpenRead(id)
            #expect(session.openOperationLanguage == .english)
            #expect(session.cancellableOpenReadID == nil)
            #expect(session.openRequest == nil)
            #expect(session.isFinishingCancelledOpen)
            #expect(session.isBusy)
            #expect(session.canEditSource)
            #expect(!session.tabs.isComposing)
            session.requestOpen()
            #expect(session.openRequest == nil)
            session.tabs.setComposing(true, in: selected)
            #expect(session.tabs.isComposing && session.isFinishingCancelledOpen)
            session.tabs.setComposing(false, in: selected)
            if returnsFile { return snapshot }
            throw SelectedTextFile.ReadError.changedWhileReading
        }

        #expect(!session.isBusy && !session.isFinishingCancelledOpen && session.openOperationLanguage == nil)
        #expect(session.fileNotice == nil)
        #expect(session.tabs.tabs.map(\.id) == [selected])
        #expect(session.tabs.selectedID == selected)
        #expect(session.tabs.recoveryDrafts == drafts)
        session.requestOpen()
        let retry = try #require(session.openRequest)
        try #require(retry != id)
        await session.openSelectedFile(retry) { _ in
            #expect(session.openOperationLanguage == .kana)
            try #require(session.beginOpenRead(retry))
            session.cancelOpenRead(id)
            #expect(session.cancellableOpenReadID == retry)
            return snapshot
        }
        #expect(session.tabs.selectedTab?.isReadOnly == true)
        #expect(session.cancellableOpenReadID == nil && !session.isFinishingCancelledOpen)
    }

    @Test func compositionBeforeTheOpenTaskDoesNotPresentAPicker() async throws {
        let delegate = ScratchApplicationDelegate(source: "原稿")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let view = try installTextView(in: window)
        session.requestOpen()
        let request = try #require(session.openRequest)
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)

        await session.openSelectedFile(request) { _ in
            Issue.record("The picker must not present during composition.")
            return nil
        }
        #expect(session.openRequest == nil)
        #expect(session.tabs.selectedID == id)
        #expect(view.hasMarkedText())
    }

    enum OpenCompositionTiming: CaseIterable {
        case beforeRead, duringRead, duringCancelledRead
    }

    @Test(arguments: OpenCompositionTiming.allCases)
    func openRechecksNativeCompositionAfterSelection(_ timing: OpenCompositionTiming) async throws {
        let delegate = ScratchApplicationDelegate(source: "原稿")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let documentID = try #require(session.tabs.selectedID)
        let view = try installTextView(in: window)
        session.applyCommittedSource("未保存の確定原稿", to: documentID)
        let drafts = session.tabs.recoveryDrafts
        session.requestOpen()
        let request = try #require(session.openRequest)
        var previousRanges: [NSRange] = []

        await session.openSelectedFile(request) { _ in
            if timing != .beforeRead { try #require(session.beginOpenRead(request)) }
            markText(in: view)
            try #require(view.hasMarkedText() && !session.tabs.isComposing)
            previousRanges = [view.selectedRange(), view.markedRange()]
            if timing == .duringCancelledRead { session.cancelOpenRead(request) }
            if timing != .beforeRead { throw SelectedTextFile.ReadError.changedWhileReading }

            // The accepted selection must not start reading while the editor has marked text.
            #expect(!session.beginOpenRead(request))
            #expect(session.cancellableOpenReadID == nil)
            return nil
        }

        if timing == .duringCancelledRead {
            #expect(session.fileNotice == nil)
        } else {
            #expect(session.fileNotice?.hasPrefix("変換を確定またはキャンセルしてから") == true)
        }
        #expect(session.openRequest == nil && !session.isBusy)
        #expect(session.tabs.tabs.map(\.id) == [documentID])
        #expect(session.tabs.selectedID == documentID)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(window.firstResponder === view)
        #expect(view.hasMarkedText() && [view.selectedRange(), view.markedRange()] == previousRanges)
    }

    @Test func compositionWhenTheReadReturnsKeepsTheCurrentDraftUntilAnExplicitRetry() async throws {
        let delegate = ScratchApplicationDelegate(source: "原稿")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let view = try installTextView(in: window)
        session.applyCommittedSource("未保存の確定原稿", to: id)
        let drafts = session.tabs.recoveryDrafts
        let file = try makeOpenFixtureURL()
        try Data("読み取り専用\r\n".utf8).write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        session.requestOpen()
        let request = try #require(session.openRequest)

        var inputRanges: [NSRange] = []
        await session.openSelectedFile(request) { _ in
            let snapshot = try await SelectedTextFile.read(from: file)
            markText(in: view)
            try #require(view.hasMarkedText() && !session.tabs.isComposing)
            inputRanges = [view.selectedRange(), view.markedRange()]
            return snapshot
        }
        #expect(session.openRequest == nil)
        #expect(session.tabs.tabs.map(\.id) == [id])
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(view.hasMarkedText())
        #expect([view.selectedRange(), view.markedRange()] == inputRanges)
        #expect(window.firstResponder === view)
        #expect(session.fileNotice != nil)

        view.unmarkText()
        session.requestOpen()
        let retry = try #require(session.openRequest)
        await session.openSelectedFile(retry) { _ in try await SelectedTextFile.read(from: file) }
        #expect(session.openRequest == nil)
        #expect(session.tabs.selectedID != id)
        #expect(session.tabs.selectedTab?.isReadOnly == true)
        #expect(session.tabs.selectedTab?.document.source == "読み取り専用\r\n")
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.fileNotice == nil)
    }

    private func makeOpenFixtureURL() throws -> URL {
        let path = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(path)
        defer { free(canonical) }
        return URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-open-\(UUID()).md")
    }

    private func installTextView(in window: NSWindow) throws -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        return view
    }

    private func markText(in view: NSTextView) {
        view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func nativeMenuOffersTabReorderingWithoutChangingTheCycleShortcuts() throws {
        let delegate = ScratchApplicationDelegate(source: "初稿")
        let menu = try #require(delegate.makeMainMenu().item(withTitle: "表示")?.submenu)
        for title in ["選択中のタブを左へ移動", "選択中のタブを右へ移動"] {
            let item = try #require(menu.item(withTitle: title))
            #expect(item.target === delegate && item.action != nil && item.keyEquivalent.isEmpty)
            #expect(!delegate.validateMenuItem(item))
        }
    }

    @Test func movingTheSelectedTabKeepsItsDocumentAndUsesTheNewOrderForCycling() throws {
        let delegate = ScratchApplicationDelegate(source: "一番目")
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        window.reportsActive = true
        let session = try #require(delegate.session)
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let selected = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存 か\u{3099}\r\n🌸", to: selected)
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.selectTab(selected)
        let tab = try #require(session.tabs.selectedTab)
        let drafts = session.tabs.recoveryDrafts
        let editor = try installTextView(in: window)
        editor.string = tab.document.source
        let selection = NSRange(location: 1, length: 0)
        editor.setSelectedRange(selection)
        let menu = try #require(delegate.makeMainMenu().item(withTitle: "表示")?.submenu)
        let left = try #require(menu.item(withTitle: "選択中のタブを左へ移動"))
        let right = try #require(menu.item(withTitle: "選択中のタブを右へ移動"))
        let moveLeft = try #require(left.action)
        let moveRight = try #require(right.action)

        try #require(delegate.validateMenuItem(left))
        _ = delegate.perform(moveLeft, with: left)
        #expect(session.tabs.tabs.map(\.id) == [selected, first, last])
        #expect(!delegate.validateMenuItem(left))
        _ = delegate.perform(moveLeft, with: left)
        #expect(session.tabs.tabs.map(\.id) == [selected, first, last])
        try #require(delegate.validateMenuItem(right))
        _ = delegate.perform(moveRight, with: right)
        _ = delegate.perform(moveRight, with: right)
        #expect(session.tabs.tabs.map(\.id) == [first, last, selected])
        #expect(!delegate.validateMenuItem(right))
        _ = delegate.perform(moveRight, with: right)
        #expect(session.tabs.tabs.map(\.id) == [first, last, selected])
        #expect(session.tabs.selectedID == selected)
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(tab.document.source.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(window.firstResponder === editor && editor.selectedRange() == selection)
        session.cycleTab(.previous)
        #expect(session.tabs.selectedID == last)
    }

    @Test(arguments: [false, true], [false, true])
    func movingATabToTheOppositeEndKeepsSelectionAndDrafts(after: Bool, movingSelected: Bool) throws {
        let session = WorkspaceSession(source: "一番目")
        for _ in 0..<3 { session.newTab() }
        let ids = session.tabs.tabs.map(\.id)
        try #require(ids.count == 4)
        let first = ids[0], last = ids[3]
        session.applyCommittedSource("未保存 か\u{3099}\r\n🌸", to: first)
        session.applyCommittedSource("末尾の追記\n", to: last)
        let before = session.tabs.tabs
        let drafts = ids.map { session.tabs.recoveryDraft(for: $0) }
        try #require(drafts[0] != nil && drafts[3] != nil)

        let source = after ? first : last
        let target = after ? last : first
        let selection = movingSelected ? source : ids[1]
        session.selectTab(selection)
        try #require(session.tabs.selectedID == selection)
        #expect(session.canReorderTabs)

        session.moveTab(source, relativeTo: target, after: after)

        let expected = after ? [ids[1], ids[2], last, first] : [last, first, ids[1], ids[2]]
        #expect(session.tabs.tabs.map(\.id) == expected)
        #expect(session.tabs.selectedID == selection)
        #expect(ids.map { session.tabs.recoveryDraft(for: $0) } == drafts)
        for tab in before {
            let current = try #require(session.tabs.tabs.first { $0.id == tab.id })
            #expect(current.document.revision == tab.document.revision)
            #expect(current.document.source.utf8.elementsEqual(tab.document.source.utf8))
        }
    }

    @Test func movingATabIgnoresSelfAndClosedTabIDs() throws {
        let session = WorkspaceSession(source: "一番目")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.newTab()
        let closed = try #require(session.tabs.selectedID)
        try #require(session.tabs.requestCloseSelected() == .closed)
        try #require(session.tabs.tabs.map(\.id) == [first, second])
        try #require(session.tabs.selectedID == second && session.canReorderTabs)

        for (source, target) in [(first, first), (first, closed), (closed, first)] {
            session.moveTab(source, relativeTo: target, after: true)
            #expect(session.tabs.tabs.map(\.id) == [first, second])
            #expect(session.tabs.selectedID == second)
        }
    }

    @Test func nativeMenuBindsBothCommandsButCannotSwitchAnOffscreenWindow() throws {
        let delegate = ScratchApplicationDelegate(source: "一番目")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        session.newTab()
        let selected = try #require(session.tabs.selectedID)
        try #require(session.canCycleTabs)
        let bar = delegate.makeMainMenu()
        let views = try #require(bar.item(withTitle: "表示")?.submenu)
        let shortcuts: [(String, String, NSEvent.ModifierFlags)] = [
            ("前のタブ", "\u{19}", [.control, .shift]), ("次のタブ", "\t", .control),
        ]
        let probe = ShortcutProbe()
        views.autoenablesItems = false
        for (title, character, modifiers) in shortcuts {
            let item = try #require(views.item(withTitle: title))
            let action = try #require(item.action)
            #expect(item.target === delegate)
            #expect(item.keyEquivalent == character)
            #expect(item.keyEquivalentModifierMask == modifiers)
            #expect(!delegate.validateMenuItem(item))
            _ = delegate.perform(action, with: item)
            #expect(session.tabs.selectedID == selected)

            // Test key-equivalent matching separately from the window visibility gate.
            item.target = probe
            item.action = #selector(ShortcutProbe.capture(_:))
            item.isEnabled = true
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: 0, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: 48))
            #expect(views.performKeyEquivalent(with: event))
            #expect(probe.lastTitle == title)
        }
    }

    @Test func closingAnUneditedTabLeavesTheWindowAndOtherDraftAlone() throws {
        let delegate = ScratchApplicationDelegate(source: "一番目")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let first = try #require(session.tabs.selectedID)
        session.applyCommittedSource("変更済み原稿", to: first)
        let drafts = session.tabs.recoveryDrafts
        session.newTab()
        try #require(session.tabs.tabs.count == 2)
        session.toggleZenMode()
        #expect(session.canRequestTabClose)
        #expect(session.prepareTabClose() == nil)
        #expect(session.pendingDiscard == nil)
        #expect(session.tabs.tabs.map(\.id) == [first])
        #expect(session.tabs.selectedID == first)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(delegate.window === window)
        #expect(session.isZenMode)
    }

    @Test func explicitEncodingCommandsAreSeparateFromOrdinaryOpenAndCannotTargetAnOffscreenWindow() throws {
        let delegate = ScratchApplicationDelegate(source: "原稿")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let file = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        let ordinary = try #require(file.item(withTitle: "読み取り専用で開く…"))
        let encodings = try #require(file.item(withTitle: "文字コードを指定して開く")?.submenu)
        #expect(ordinary.keyEquivalent == "o" && ordinary.keyEquivalentModifierMask == .command)
        #expect(encodings.item(withTitle: "Shift-JISで編集用に開く…") == nil)
        #expect(encodings.item(withTitle: "EUC-JPで編集用に開く…") == nil)
        for title in ["Shift-JISで開く（読み取り専用）…", "EUC-JPで開く（読み取り専用）…"] {
            let item = try #require(encodings.item(withTitle: title))
            let action = try #require(item.action)
            #expect(action != ordinary.action && item.target === delegate && item.keyEquivalent.isEmpty)
            #expect(!delegate.validateMenuItem(item))
            _ = delegate.perform(action, with: item)
            #expect(session.openRequest == nil)
        }
    }

    @Test func closeTabMenuIsDistinctFromCloseWindowAndCannotTargetAnOffscreenWindow() throws {
        let delegate = ScratchApplicationDelegate(source: "原稿")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let bar = delegate.makeMainMenu()
        let file = try #require(bar.item(withTitle: "ファイル")?.submenu)
        let closeTab = try #require(file.item(withTitle: "選択中のタブを閉じる"))
        let closeWindow = try #require(file.item(withTitle: "ウィンドウを閉じる"))
        #expect(closeWindow.action == #selector(NSWindow.performClose(_:)))
        #expect(closeWindow.keyEquivalent == "w")
        #expect(closeWindow.keyEquivalentModifierMask == [.command, .shift])
        #expect(closeWindow.target == nil) // Keep AppKit's window responder chain.
        #expect(closeTab.keyEquivalent == "w")
        #expect(closeTab.keyEquivalentModifierMask == .command)
        #expect(closeTab.target === delegate)
        #expect(!delegate.validateMenuItem(closeTab))
        let action = try #require(closeTab.action)
        _ = delegate.perform(action, with: closeTab)
        #expect(session.tabs.selectedID == id)
        #expect(session.pendingDiscard == nil)
        session.requestTabClose()
        #expect(session.tabs.selectedID == id)
        #expect(session.prepareTabClose() == nil)
        #expect(session.tabs.tabs.isEmpty)
        #expect(!session.canRequestTabClose)
        #expect(delegate.window === window)
    }

    @Test func windowTeardownInvalidatesAnOutstandingTabConfirmation() throws {
        let delegate = ScratchApplicationDelegate(source: "原稿")
        let window = delegate.prepareWindow()
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("変更済み原稿", to: id)
        session.requestTabClose()
        #expect(session.pendingDiscard == nil)
        let request = try #require(session.prepareTabClose())
        #expect(session.isBusy)

        window.close()
        #expect(delegate.session == nil)
        #expect(!session.isBusy)
        #expect(session.resolveTabDiscard(request, discard: true) == nil)
        #expect(session.tabs.selectedTab?.document.source == "変更済み原稿")
    }

    private func expectBlocked(_ session: WorkspaceSession, current: UUID, target: UUID) {
        let ids = session.tabs.tabs.map(\.id)
        #expect(session.canReorderTabs == false)
        session.moveTab(target, relativeTo: current, after: true)
        #expect(session.tabs.tabs.map(\.id) == ids)
        #expect(!session.canCycleTabs)
        #expect(!session.canRequestTabClose)
        #expect(!session.canMoveSelectedTab(.previous) && !session.canMoveSelectedTab(.next))
        session.moveSelectedTab(.previous)
        session.moveSelectedTab(.next)
        session.cycleTab(.next)
        session.cycleTab(.previous)
        session.selectTab(target)
        #expect(session.prepareTabClose() == nil)
        #expect(session.tabs.selectedID == current)
        #expect(session.tabs.tabs.map(\.id) == ids)
        #expect(session.pendingDiscard == nil)
    }

    @MainActor
    private final class ShortcutProbe: NSObject {
        private(set) var lastTitle: String?

        @objc func capture(_ item: NSMenuItem) { lastTitle = item.title }
    }
}
