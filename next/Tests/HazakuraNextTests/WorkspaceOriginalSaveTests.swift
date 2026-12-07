import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Testing
@testable import HazakuraNext

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceOriginalSaveTests {
    @Test(arguments: ["main.swift", "settings.conf", "config.json", "data.csv", "sample.log", "Makefile", "notes.unknown"])
    func editsAndSavesSafeTextWithoutDependingOnTheFilename(_ name: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = fixture.directory.appending(path: name)
        let source = "value=桜\r\nnext\n"
        try (fixture.bom + Data(source.utf8)).write(to: file, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "合成原稿", recovery: RecoveryCheckpointQueue(store: store))
        let id = try await openForEditing(file, in: session)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.name == name)
        #expect(session.tabs.selectedTab?.document.source == source)

        let edited = source + "end\r"
        session.applyCommittedSource(edited, to: id)
        let save = try #require(session.requestOriginalSave())
        await save.value

        let expected = fixture.bom + Data(edited.utf8)
        #expect(try Data(contentsOf: file) == expected)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == expected)
        #expect(!session.canSaveOriginal)
    }

    enum HistoryCondition: CaseIterable, Sendable { case existing, absent, unreadable }

    @Test(arguments: HistoryCondition.allCases)
    func confirmedSaveIsIndependentOfTheHistoryOutcome(_ condition: HistoryCondition) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let previous = "前の版\r\n"
        let edited = "保存した版\r\n"
        try (fixture.bom + Data(previous.utf8)).write(to: fixture.file, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let historyDirectory = fixture.directory.appending(path: "history", directoryHint: .isDirectory)
        let historyStore = SavedVersionHistoryStore(directory: historyDirectory)
        let session = WorkspaceSession(source: "合成原稿", recovery: RecoveryCheckpointQueue(store: store),
                                       savedVersionHistoryStore: historyStore)
        let id = try await openForEditing(fixture.file, in: session)
        let confirmedOriginal = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        let originalKey = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: confirmedOriginal.version)
        let entry: SavedVersionHistory.Entry?
        let manifest = historyDirectory.appending(path: "versions.manifest")
        let corrupt = Data("broken history".utf8)
        switch condition {
        case .existing:
            entry = try await historyStore.record(previous, for: originalKey, at: Date(timeIntervalSinceReferenceDate: 10))
        case .absent:
            entry = nil
        case .unreadable:
            entry = try await historyStore.record(previous, for: originalKey, at: Date(timeIntervalSinceReferenceDate: 10))
            try corrupt.write(to: manifest)
        }

        let unrelated = RecoveryDraft(id: UUID(), revision: 1, source: "別の復旧記録")
        try await store.checkpoint(unrelated)
        session.applyCommittedSource(edited, to: id)
        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(edited.utf8))
        #expect(session.tabs.selectedTab?.isDirty == false)
        #expect(session.tabs.selectedTab?.document.source == edited)
        #expect(try await store.drafts() == [unrelated])
        let reopened = try await SelectedTextFile.read(from: fixture.file)
        let newKey = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: reopened.version)
        #expect(originalKey != newKey)
        switch condition {
        case .existing:
            #expect(try await historyStore.versions(for: newKey) == [try #require(entry)])
            #expect(try await historyStore.versions(for: originalKey).isEmpty)
        case .absent:
            #expect(FileManager.default.fileExists(atPath: historyDirectory.path) == false)
        case .unreadable:
            #expect(try Data(contentsOf: manifest) == corrupt)
            #expect(session.fileNotice?.contains("保存版履歴を新しい原本に引き継げませんでした") == true)
        }
    }

    @Test func tenMiBManuscriptCanBeOpenedSearchedCheckpointedAndSaved() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let limit = 10 * 1024 * 1024
        let line = String(repeating: "桜", count: 64) + "\r\n"
        let marker = "合成原稿の終点"
        let lineCount = (limit - marker.utf8.count - 1) / line.utf8.count
        let padding = limit - marker.utf8.count - lineCount * line.utf8.count
        let prefix = String(repeating: line, count: lineCount) + String(repeating: "x", count: padding)
        let savedMarker = "合成原稿の改稿"
        let savedSource: String

        // Scope each session and queue so only the fixture and expected content carry forward.
        do {
            let source = prefix + marker
            try #require(source.utf8.count == limit)
            try Data(source.utf8).write(to: fixture.file, options: .withoutOverwriting)
            let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "合成原稿", recovery: queue)
            let id = try await openForEditing(fixture.file, in: session)
            try #require(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)

            session.requestLineJump()
            let jump = try #require(session.lineJumpRequest)
            try #require(session.confirmLineJump(jump.id, line: lineCount + 1))
            #expect(session.takeSourceReveal(jump.id, documentID: id, editorSource: source)
                    == NSRange(location: line.utf16.count * lineCount, length: 0))
            session.requestSourceSearch()
            let search = try #require(session.sourceSearchRequest)
            let report = try #require(await session.searchSource(search.id, query: marker))
            #expect(report.results.matches.map(\.range) == [NSRange(location: prefix.utf16.count, length: marker.utf16.count)])
            session.dismissSourceSearch(search.id)

            savedSource = prefix + savedMarker
            try #require(savedSource.utf8.count == limit)
            session.applyCommittedSource(savedSource, to: id)
            let draft = try #require(session.tabs.recoveryDraft(for: id))
            await queue.waitForCurrentWorker()
            try #require(queue.hasCheckpointed(draft))
            let write = try #require(session.requestOriginalSave())
            await write.value
            #expect(try Data(contentsOf: fixture.file) == Data(savedSource.utf8))
            #expect(session.tabs.selectedTab?.isDirty == false)
            #expect(try await store.drafts().isEmpty)
        }

        let unsavedMarker = "合成原稿の続稿"
        let unsavedSource = prefix + unsavedMarker
        let checkpoint: RecoveryDraft
        do {
            let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "合成原稿", recovery: queue)
            let id = try await openForEditing(fixture.file, in: session)
            let reopened = try #require(session.tabs.selectedTab)
            let savedBytesMatch = reopened.document.source.utf8.elementsEqual(savedSource.utf8)
            #expect(savedBytesMatch, "Reopening must preserve every saved UTF-8 byte.")
            #expect(reopened.document.source.hasSuffix(savedMarker))
            #expect(reopened.isDirty == false)
            session.requestRecovery()
            try #require(session.showsRecovery)
            #expect(try await session.recoveryCandidates().isEmpty)
            session.showsRecovery = false

            session.applyCommittedSource(unsavedSource, to: id)
            checkpoint = try #require(session.tabs.recoveryDraft(for: id))
            await queue.waitForCurrentWorker()
            try #require(queue.hasCheckpointed(checkpoint))
        }

        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let scratchID = try #require(session.tabs.selectedID)
        session.requestRecovery()
        try #require(session.showsRecovery)
        let candidates = try await session.recoveryCandidates()
        try #require(candidates.count == 1)
        let candidate = try #require(candidates.first)
        let checkpointMatches = candidate == checkpoint
        #expect(checkpointMatches, "The candidate must match the checkpointed ID, revision, and UTF-8 bytes.")
        try #require(session.restore(candidate) == .restored)
        await queue.waitForCurrentWorker()

        let restored = try #require(session.tabs.selectedTab)
        let restoredDraft = try #require(session.tabs.recoveryDraft(for: restored.id))
        let restoredBytesMatch = restored.document.source.utf8.elementsEqual(unsavedSource.utf8)
        #expect(restoredBytesMatch, "Restoration must preserve every unsaved UTF-8 byte.")
        #expect(restored.document.source.hasSuffix(unsavedMarker))
        #expect(session.tabs.tabs.map(\.id) == [scratchID, restored.id])
        #expect(restoredDraft.id != candidate.id)
        #expect(restored.isDirty)
        #expect(restored.originalSaveBaseline == nil)
        #expect(session.canSaveOriginal == false)
        #expect(try Data(contentsOf: fixture.file) == Data(savedSource.utf8))
    }

    @Test(arguments: [false, true])
    func selectingAnAlreadyOpenOriginalReturnsToItsDraft(_ full: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        session.applyCommittedSource("手元の推敲\r\n", to: id)
        await queue.waitForCurrentWorker()
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        #expect(baseline.hasObservedParent)
        session.newTab()
        if full {
            for _ in session.tabs.tabs.count..<ScratchTabs.limit { session.newTab() }
            #expect(session.tabs.tabs.count == ScratchTabs.limit)
        }
        let ids = session.tabs.tabs.map(\.id)
        try #require(session.tabs.selectedID != id)
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request) { _ in
            SelectedOpenAccess(url: fixture.file, needsStop: false)
        }
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.tabs.map(\.id) == ids)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(session.fileNotice == nil)
        #expect(session.canSaveOriginal)
        if full {
            let other = fixture.directory.appending(path: "別の原稿.txt")
            try Data("別の原稿".utf8).write(to: other, options: .withoutOverwriting)
            session.requestOpenForEditing()
            let fullRequest = try #require(session.openRequest)
            await session.openSelectedFileForEditing(fullRequest) { _ in
                SelectedOpenAccess(url: other, needsStop: false)
            }
            #expect(session.tabs.selectedID == id)
            #expect(session.tabs.tabs.map(\.id) == ids)
            #expect(session.fileNotice?.contains("別のタブを閉じ") == true)
        }
    }

    @Test func reselectingTheExactOriginalAfterDeniedAccessOnlyReattachesTheGrant() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別の原稿", recovery: queue)
        _ = NSApplication.shared
        let window = RegrantTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
        session.window = window
        let initialGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: initialGrant)
        let tab = try #require(session.tabs.selectedTab)
        let baseline = try #require(tab.originalSaveBaseline)
        try #require(baseline.hasObservedParent && initialGrant.access != nil)
        let ids = session.tabs.tabs.map(\.id)
        let id = tab.id
        let source = tab.document.source
        let coordinator = TextKitEditor(initialText: source, documentID: id, canEdit: { session.canEditSource },
                                        onCompositionChange: { session.tabs.setComposing($0, in: id) }) { text in
            session.applyCommittedSource(text, to: id)
        }.makeCoordinator()
        let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
        let editor = try #require(scroll.documentView as? NSTextView)
        let undo = try #require(editor.undoManager)
        window.contentView = scroll
        defer {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }
        try #require(window.makeFirstResponder(editor) && window.firstResponder === editor)
        editor.setSelectedRange(NSRange(location: 0, length: "原本".utf16.count))
        try #require(session.canDecorateSelectedMarkdown)
        session.decorateSelectedMarkdown(.bold)
        let edited = "**原本**\r\n次の行\n"
        let selection = editor.selectedRange()
        try #require(editor.string.utf8.elementsEqual(edited.utf8) && undo.canUndo)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let failed = try #require(session.requestOriginalSave { attempt, url in
            try #require(attempt.documentID == id && attempt.draft == draft && url == fixture.file)
            #expect(try await store.drafts() == [draft])
            throw OriginalFileWriter.SaveError.selectionAccessDenied
        })
        await failed.value
        let failureNotice = try #require(session.fileNotice)
        #expect(failureNotice.contains("保存していません"))
        #expect(failureNotice.contains("原本を開き直してアクセスを取り直す"))
        #expect(failureNotice.hasSuffix("[S01]"))
        #expect(!failureNotice.contains(fixture.file.path))
        #expect(initialGrant.access != nil, "A failed save must keep its existing association.")
        #expect(session.canSaveOriginal && session.canSaveDocument)
        #expect(session.firstSaveRequest == nil && session.saveCopyRequest == nil)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)

        let beforeReselect = Set(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path))
        let renewedGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: renewedGrant)
        #expect(initialGrant.access == nil && renewedGrant.access != nil)
        let renewedNotice = try #require(session.fileNotice)
        #expect(renewedNotice.contains("原本を選び直しました。まだ保存していません。"))
        #expect(renewedNotice.contains("⌘S"))
        #expect(session.tabs.selectedID == id && session.tabs.tabs.map(\.id) == ids)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(editor.string.utf8.elementsEqual(edited.utf8))
        #expect(editor.selectedRange() == selection && editor.undoManager === undo)
        #expect(session.isSavingOriginal == false && session.firstSaveRequest == nil && session.saveCopyRequest == nil)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)) == beforeReselect)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)

        try #require(undo.canUndo)
        undo.undo()
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        try #require(undo.canRedo)
        undo.redo()
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(edited.utf8) == true)
        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(edited.utf8))
        #expect(session.tabs.selectedID == id && session.tabs.selectedTab?.isDirty == false)
        #expect(session.tabs.recoveryDraft(for: id) == nil)
        #expect(try await store.drafts().isEmpty)
    }

    @Test func aTransientAccessDenialStillPermitsAnExplicitSaveWithoutReselecting() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別の原稿", recovery: RecoveryCheckpointQueue(store: store))
        let initialGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: initialGrant)
        let id = try #require(session.tabs.selectedID)
        let edited = "追記した原稿\r\n"
        session.applyCommittedSource(edited, to: id)
        await (try #require(session.requestOriginalSave { _, _ in
            throw OriginalFileWriter.SaveError.selectionAccessDenied
        })).value
        try #require(initialGrant.access != nil && session.canSaveDocument)
        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(edited.utf8))
        #expect(try await store.drafts().isEmpty)

        let duplicate = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: duplicate)
        #expect(initialGrant.access != nil && duplicate.access == nil, "Success must clear earlier regrant eligibility.")
        #expect(session.tabs.selectedID == id && session.fileNotice == nil)
    }

    enum RefusedOriginalReselection: CaseIterable, Sendable {
        case cancelled, stale, bytesChanged, versionOnlyChanged, otherPath, replacedParentAtSamePath
    }

    @Test(arguments: RefusedOriginalReselection.allCases)
    func deniedOriginalAccessDoesNotAcceptAnUnmatchedOrCancelledSelection(_ scenario: RefusedOriginalReselection) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let parent = fixture.directory.appending(path: "原本の親", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let file = parent.appending(path: fixture.file.lastPathComponent)
        try fixture.originalBytes.write(to: file, options: .withoutOverwriting)
        let otherParent = fixture.directory.appending(path: "別の親", directoryHint: .isDirectory)
        let otherFile = otherParent.appending(path: file.lastPathComponent)
        if scenario == .otherPath || scenario == .replacedParentAtSamePath {
            try FileManager.default.createDirectory(at: otherParent, withIntermediateDirectories: false)
            // Create the alias before capturing the baseline so the file version itself can match.
            try FileManager.default.linkItem(at: file, to: otherFile)
        }
        let picked = scenario == .otherPath ? otherFile : file
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別の原稿", recovery: RecoveryCheckpointQueue(store: store))
        let oldGrant = AccessLifetime()
        try await reselect(file, in: session, tracking: oldGrant)
        let tab = try #require(session.tabs.selectedTab)
        let baseline = try #require(tab.originalSaveBaseline)
        try #require(baseline.hasObservedParent && oldGrant.access != nil)
        let ids = session.tabs.tabs.map(\.id)
        session.applyCommittedSource("手元の変更\r\n", to: tab.id)
        let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
        await (try #require(session.requestOriginalSave { _, _ in
            throw OriginalFileWriter.SaveError.selectionAccessDenied
        })).value
        var diskBytes = fixture.originalBytes
        switch scenario {
        case .bytesChanged:
            let appended = Data("外部からの追記\n".utf8)
            let handle = try FileHandle(forWritingTo: file)
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: appended)
            try handle.close()
            diskBytes.append(appended)
        case .versionOnlyChanged:
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            let mtime = try #require(attributes[.modificationDate] as? Date)
            // Move mtime forward to avoid also moving birthtime backward on APFS.
            try FileManager.default.setAttributes([.modificationDate: mtime.addingTimeInterval(120)],
                                                  ofItemAtPath: file.path)
        case .replacedParentAtSamePath:
            let retired = fixture.directory.appending(path: "元の親", directoryHint: .isDirectory)
            // Moving whole directories preserves the leaf's hard-linked identity and file version.
            try FileManager.default.moveItem(at: parent, to: retired)
            try FileManager.default.moveItem(at: otherParent, to: parent)
        case .otherPath, .cancelled, .stale:
            break
        }
        let selectedFile = try await SelectedTextFile.readForEditing(from: picked)
        try #require(selectedFile.hasObservedParent && selectedFile.version.identifiesSameObject(as: baseline.version))
        try #require((selectedFile.version == baseline.version) == (scenario != .bytesChanged && scenario != .versionOnlyChanged))
        try #require(selectedFile.originalBytes == diskBytes)

        let rejectedGrant = AccessLifetime()
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request) { _ in
            if scenario == .cancelled { return nil }
            if scenario == .stale { session.cancelOpen(request) }
            return rejectedGrant.selection(for: picked)
        }
        #expect(oldGrant.access != nil && rejectedGrant.access == nil)
        #expect(session.fileNotice?.contains("原本を選び直しました") != true)
        if scenario == .bytesChanged || scenario == .versionOnlyChanged || scenario == .replacedParentAtSamePath {
            #expect(session.fileNotice?.contains("保存先は変更していません") == true)
        }
        #expect(session.tabs.selectedID == tab.id && session.tabs.tabs.map(\.id) == ids)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
        #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(session.isSavingOriginal == false && session.firstSaveRequest == nil && session.saveCopyRequest == nil)
        #expect(try Data(contentsOf: file) == diskBytes)
        #expect(try Data(contentsOf: picked) == diskBytes)
    }

    @Test(arguments: [OriginalFileWriter.SaveError.accessDenied, .coordinationFailed, .unsupportedMetadata, .replacementFailed,
                      .parentAccessDenied, .materializationUnavailable])
    func otherSaveFailuresDoNotAllowAReselectionToRefreshTheGrant(_ failure: OriginalFileWriter.SaveError) async throws {
        let expectedCode = switch failure {
        case .selectionAccessDenied: "S01"
        case .accessDenied: "S02"
        case .coordinationFailed: "S03"
        case .unsupportedMetadata: "S04"
        case .replacementFailed: "S05"
        case .parentAccessDenied: "S06"
        case .materializationUnavailable: "S07"
        case .multipleNames: "S08"
        }
        try await checkSaveRefusalWithoutRegrant(failure, expectedCode: expectedCode)
    }

    @Test func sharedWriterAccessDenialShowsS02AndKeepsTheSavedAssociation() async throws {
        try await checkSaveRefusalWithoutRegrant(SelectedTextCopyWriter.WriteError.accessDenied, expectedCode: "S02")
    }

    private func checkSaveRefusalWithoutRegrant(_ failure: any Error, expectedCode: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別の原稿", recovery: RecoveryCheckpointQueue(store: store))
        let oldGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: oldGrant)
        let tab = try #require(session.tabs.selectedTab)
        let baseline = try #require(tab.originalSaveBaseline)
        try #require(oldGrant.access != nil && baseline.hasObservedParent)
        session.applyCommittedSource("手元の変更\r\n", to: tab.id)
        let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
        await (try #require(session.requestOriginalSave { _, _ in throw failure })).value
        let notice = try #require(session.fileNotice)
        #expect(notice.hasSuffix("[\(expectedCode)]"))
        if expectedCode == "S07" {
            #expect(notice.contains("Finder"))
            #expect(notice.contains("コピーを保存"))
        }
        #expect(!notice.contains("アクセスを取り直す"))
        #expect(!notice.contains(fixture.file.path) && !notice.contains(fixture.file.lastPathComponent))
        #expect(session.canSaveCopy)

        let duplicate = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: duplicate)
        #expect(oldGrant.access != nil && duplicate.access == nil)
        #expect(session.fileNotice == nil)
        #expect(session.tabs.selectedID == tab.id && session.tabs.recoveryDraft(for: tab.id) == draft)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(try await store.drafts() == [draft])
        #expect(session.firstSaveRequest == nil && session.saveCopyRequest == nil)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
    }

    @Test func parentAccessRefusalRetiresAnEarlierFileReselectionWithoutChangingTheDraft() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別の原稿", recovery: RecoveryCheckpointQueue(store: store))
        let heldGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: heldGrant)
        let tab = try #require(session.tabs.selectedTab)
        let baseline = try #require(tab.originalSaveBaseline)
        try #require(baseline.hasObservedParent && heldGrant.access != nil)
        session.applyCommittedSource("手元の追記\r\n", to: tab.id)
        let draft = try #require(session.tabs.recoveryDraft(for: tab.id))

        await (try #require(session.requestOriginalSave { _, _ in throw OriginalFileWriter.SaveError.selectionAccessDenied })).value
        #expect(session.fileNotice?.hasSuffix("[S01]") == true)
        await (try #require(session.requestOriginalSave { _, _ in throw OriginalFileWriter.SaveError.parentAccessDenied })).value
        let notice = try #require(session.fileNotice)
        #expect(notice.hasSuffix("[S06]") && notice.contains("コピーを保存…"))
        #expect(session.canSaveOriginal && session.canSaveCopy)

        let pickedAgain = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: pickedAgain)
        #expect(heldGrant.access != nil && pickedAgain.access == nil)
        #expect(session.tabs.selectedID == tab.id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
    }

    @Test(arguments: [false, true])
    func confirmedSaveOnlyReplacesTheSelectedHardLink(externalChange: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let alias = fixture.directory.appending(path: "ほかの名前.md")
        try FileManager.default.linkItem(at: fixture.file, to: alias)
        let session = WorkspaceSession(source: "", recovery: RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: fixture.recoveryDirectory)))
        let tab = try await openForEditing(fixture.file, in: session)
        session.applyCommittedSource("第一稿", to: tab)
        await (try #require(session.requestOriginalSave())).value
        let stale = try #require(session.linkedOriginalSaveNotice)
        session.applyCommittedSource("改稿", to: tab)
        #expect(session.confirmLinkedOriginalSave(stale.id) == nil)
        await (try #require(session.requestOriginalSave())).value
        let notice = try #require(session.linkedOriginalSaveNotice)
        #expect(try Data(contentsOf: alias) == fixture.originalBytes)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        if externalChange { try Data("外部の更新".utf8).write(to: alias) }
        await (try #require(session.confirmLinkedOriginalSave(notice.id))).value
        if externalChange {
            #expect(session.selectedOriginalSaveConflict != nil)
            #expect(session.tabs.selectedTab?.isDirty == true)
            #expect(try Data(contentsOf: fixture.file) == Data("外部の更新".utf8))
        } else {
            let firstBytes = fixture.bom + Data("改稿".utf8)
            #expect(try Data(contentsOf: fixture.file) == firstBytes)
            #expect(try Data(contentsOf: alias) == fixture.originalBytes)
            let nextLink = fixture.directory.appending(path: "同期後の名前.md")
            try FileManager.default.linkItem(at: fixture.file, to: nextLink)
            session.applyCommittedSource("第二稿", to: tab)
            await (try #require(session.requestOriginalSave())).value
            #expect(session.tabs.selectedTab?.isDirty == false)
            #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data("第二稿".utf8))
            #expect(try Data(contentsOf: nextLink) == firstBytes)
        }
    }

    @Test(arguments: [false, true])
    func grantingOriginalFolderRetriesOnlyTheReviewedVersion(externallyChanged: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "", recovery: RecoveryCheckpointQueue(store: store))
        let window = RegrantTestWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        session.window = window
        defer { withExtendedLifetime(window) {} }
        try await reselect(fixture.file, in: session, tracking: AccessLifetime())
        let tab = try #require(session.tabs.selectedTab)
        session.applyCommittedSource("手元の版", to: tab.id)
        await (try #require(session.requestOriginalSave { _, _ in throw OriginalFileWriter.SaveError.parentAccessDenied })).value
        let notice = try #require(session.originalSaveCopyNotice)
        let stale = try #require(session.originalSaveFolderSelection(notice.id))
        session.applyCommittedSource("手元の確定版", to: tab.id)
        let ticket = try #require(session.originalSaveFolderSelection(notice.id))
        let wrong = SelectedOpenAccess(url: fixture.directory.deletingLastPathComponent(), needsStop: false)
        #expect(session.retryOriginalSave(ticket, folder: wrong) == nil)
        let previous = Data("外部の版".utf8)
        if externallyChanged { try previous.write(to: fixture.file) }
        let folder = SelectedOpenAccess(url: fixture.directory, needsStop: false)
        #expect(session.retryOriginalSave(stale, folder: folder) == nil)
        let save = try #require(session.retryOriginalSave(ticket, folder: folder))
        await save.value
        #expect(session.retryOriginalSave(ticket, folder: folder) == nil)
        if externallyChanged {
            #expect(try Data(contentsOf: fixture.file) == previous)
            #expect(session.tabs.recoveryDraft(for: tab.id) != nil)
        } else {
            #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data("手元の確定版".utf8))
            #expect(session.tabs.recoveryDraft(for: tab.id) == nil)
        }
    }

    @Test func metadataRefusalOffersSaveAsForTheSameTab() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "", recovery: RecoveryCheckpointQueue(store: store))
        let window = RegrantTestWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        session.window = window
        defer { withExtendedLifetime(window) {} }
        try await reselect(fixture.file, in: session, tracking: AccessLifetime())
        let tab = try #require(session.tabs.selectedTab)
        session.applyCommittedSource("新しい本文", to: tab.id)
        await (try #require(session.requestOriginalSave { _, _ in throw OriginalFileWriter.SaveError.unsupportedMetadata })).value
        let notice = try #require(session.originalSaveAsNotice)
        session.requestOriginalSaveAs(UUID())
        #expect(session.firstSaveRequest == nil)
        session.requestOriginalSaveAs(notice.id)
        let destination = try #require(session.firstSaveRequest)
        #expect(destination.attempt.documentID == tab.id)
        #expect(destination.attempt.source == "新しい本文")
        session.cancelFirstSave(destination.id)
        #expect(session.tabs.selectedTab?.document.source == "新しい本文")
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
    }

    @Test(arguments: [false, true])
    func parentAccessRefusalOffersACopyOfTheLatestCommittedSource(viaTabClose: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別の原稿", recovery: queue)
        _ = NSApplication.shared
        let window = RegrantTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
        session.window = window
        defer { withExtendedLifetime(window) {} }
        let heldGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: heldGrant)
        let tab = try #require(session.tabs.selectedTab)
        let baseline = try #require(tab.originalSaveBaseline)
        try #require(heldGrant.access != nil)
        session.applyCommittedSource("保存を試した本文\r\n", to: tab.id)
        let writer: @MainActor (ScratchTabs.OriginalSaveAttempt, URL) async throws -> OriginalFileWriter.Receipt = { _, _ in
            throw OriginalFileWriter.SaveError.parentAccessDenied
        }
        let save: Task<Void, Never>?
        if viaTabClose {
            let close = try #require(session.prepareTabClose())
            save = session.saveAndCloseTab(close, writeOriginal: writer)
        } else {
            save = session.requestOriginalSave(write: writer)
        }
        await (try #require(save)).value

        #expect(session.fileNotice?.hasSuffix("[S06]") == true)
        let noticeID = try #require(session.originalSaveCopyNotice?.id)
        #expect(session.canRequestOriginalSaveCopy)
        session.requestOriginalSaveCopy(UUID())
        #expect(session.saveCopyRequest == nil)
        #expect(session.originalSaveCopyNotice?.id == noticeID)

        let latestSource = "拒否のあとに確定した本文 か\u{3099}\r\n"
        session.applyCommittedSource(latestSource, to: tab.id)
        #expect(session.canRequestOriginalSaveCopy)
        #expect(session.originalSaveCopyNotice?.id == noticeID)
        let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
        session.requestOriginalSaveCopy(noticeID)
        let copy = try #require(session.saveCopyRequest)
        #expect(copy.documentID == tab.id && copy.source.utf8.elementsEqual(latestSource.utf8))
        #expect(copy.isAssistRescue == false && session.firstSaveRequest == nil)
        #expect(session.tabs.selectedID == tab.id, "Requesting a copy must leave the original tab open.")
        session.cancelSaveCopy(copy.id)

        #expect(session.saveCopyRequest == nil)
        #expect(session.tabs.selectedID == tab.id && heldGrant.access != nil)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
        await queue.waitForCurrentWorker()
        #expect(try await store.drafts() == [draft])
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
    }

    @Test(arguments: [false, true])
    func materializationRefusalRevealsOnlyTheCurrentSelectedOriginalInFinder(editedDuringWrite: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = fixture.directory.appending(path: "桜%2F原稿 #1.md")
        try fixture.originalBytes.write(to: original, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別の原稿", recovery: queue)
        _ = NSApplication.shared
        let window = RegrantTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
        session.window = window
        defer { withExtendedLifetime(window) {} }
        let otherID = try #require(session.tabs.selectedID)
        let heldGrant = AccessLifetime()
        try await reselect(original, in: session, tracking: heldGrant)
        let tab = try #require(session.tabs.selectedTab)
        let baseline = try #require(tab.originalSaveBaseline)
        try #require(tab.id != otherID && heldGrant.access != nil)
        session.applyCommittedSource("手元の追記\r\n", to: tab.id)
        let draft = try #require(session.tabs.recoveryDraft(for: tab.id))

        let laterSource = draft.source + "保存中に確定した追記\r\n"
        await (try #require(session.requestOriginalSave { _, _ in
            if editedDuringWrite { session.applyCommittedSource(laterSource, to: tab.id) }
            throw OriginalFileWriter.SaveError.materializationUnavailable
        })).value
        #expect(session.fileNotice?.hasSuffix("[S07]") == true)
        if editedDuringWrite {
            #expect(session.originalSaveFinderNotice == nil)
            #expect(session.tabs.selectedID == tab.id)
            #expect(session.tabs.selectedTab?.document.source == laterSource)
            #expect(heldGrant.access != nil)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            await queue.waitForCurrentWorker()
            let latest = try #require(session.tabs.recoveryDraft(for: tab.id))
            #expect(latest.revision > draft.revision && latest.source == laterSource)
            #expect(try await store.drafts() == [latest])
            #expect(try Data(contentsOf: original) == fixture.originalBytes)
            return
        }
        let notice = try #require(session.originalSaveFinderNotice)
        var revealed: [URL] = []
        let selectInFinder: @MainActor (URL) -> Void = { revealed.append($0) }
        session.revealOriginalSaveInFinder(UUID(), selectInFinder: selectInFinder)
        #expect(revealed.isEmpty)
        session.revealOriginalSaveInFinder(notice.id, selectInFinder: selectInFinder)
        #expect(revealed.map { $0.path(percentEncoded: false) } == [original.path(percentEncoded: false)])

        session.selectTab(otherID)
        try #require(session.tabs.selectedID == otherID)
        #expect(session.originalSaveFinderNotice == nil)
        session.selectTab(tab.id)
        try #require(session.tabs.selectedID == tab.id)
        #expect(session.originalSaveFinderNotice == nil)
        session.revealOriginalSaveInFinder(notice.id, selectInFinder: selectInFinder)
        #expect(revealed.count == 1)
        #expect(heldGrant.access != nil)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(try Data(contentsOf: original) == fixture.originalBytes)
    }

    private final class RegrantTestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    private final class AccessLifetime {
        weak var access: SelectedOpenAccess?

        func selection(for url: URL) -> SelectedOpenAccess {
            let selected = SelectedOpenAccess(url: url, needsStop: false)
            access = selected
            return selected
        }
    }

    private func reselect(_ file: URL, in session: WorkspaceSession, tracking grant: AccessLifetime) async throws {
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request) { _ in grant.selection(for: file) }
    }

    @Test(arguments: [false, true])
    func selectingAnExternallyEditedOriginalFlagsTheChangeWithoutReplacingTheDraft(_ dirty: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        if dirty { session.applyCommittedSource("手元の推敲\r\n", to: id) }
        await queue.waitForCurrentWorker()
        let draft = session.tabs.recoveryDraft(for: id)
        let source = try #require(session.tabs.selectedTab?.document.source)
        let append = Data("外部から追記\r\n".utf8)
        let handle = try FileHandle(forWritingTo: fixture.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: append)
        try handle.close()
        let disk = try await SelectedTextFile.read(from: fixture.file)
        try #require(disk.workspaceTabFingerprint == baseline.workspaceTabFingerprint)
        session.newTab()
        let ids = session.tabs.tabs.map(\.id)
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request) { _ in
            SelectedOpenAccess(url: fixture.file, needsStop: false)
        }
        #expect(session.tabs.selectedID == id && session.tabs.tabs.map(\.id) == ids)
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == (draft.map { [$0] } ?? []))
        #expect(session.selectedOriginalSaveConflict == nil)
        #expect(session.fileNotice?.contains("ディスク") == true)
        #expect(session.comparisonRequestID == nil, "Comparison is an explicit action.")
        #expect(try Data(contentsOf: fixture.file) == disk.originalBytes)

        let change = try #require(session.reopenedDiskChange)
        session.tabs.setComposing(true, in: id)
        session.requestReopenedDiskComparison(change.id)
        #expect(session.comparisonRequestID == nil)
        session.tabs.setComposing(false, in: id)
        session.requestReopenedDiskComparison(change.id)
        let comparisonID = try #require(session.comparisonRequestID)
        let newerBytes = disk.originalBytes + Data("その後の追記\n".utf8)
        let secondWrite = try FileHandle(forWritingTo: fixture.file)
        try secondWrite.seekToEnd()
        try secondWrite.write(contentsOf: Data("その後の追記\n".utf8))
        try secondWrite.close()
        await session.readOriginalComparison(comparisonID) { _ in
            Issue.record("Already observed the disk version; do not open another picker.")
            return nil
        }
        let report = try #require(session.comparisonReport)
        #expect(report.comparison.diskStatus == .modified)
        #expect(report.comparison.baseline.version == baseline.version)
        #expect(report.comparison.disk.originalBytes == disk.originalBytes)
        #expect(report.comparison.draftSource.utf8.elementsEqual(source.utf8))
        session.dismissOriginalComparison(report.id)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == (draft.map { [$0] } ?? []))
        #expect(try Data(contentsOf: fixture.file) == newerBytes)
        session.requestReopenedDiskComparison(change.id)
        #expect(session.comparisonRequestID == nil)

        session.requestOpenForEditing()
        let again = try #require(session.openRequest)
        await session.openSelectedFileForEditing(again) { _ in
            SelectedOpenAccess(url: fixture.file, needsStop: false)
        }
        let freshChange = try #require(session.reopenedDiskChange)
        let otherID = try #require(ids.first(where: { $0 != id }))
        session.selectTab(otherID)
        session.selectTab(id)
        #expect(session.reopenedDiskChange == nil)
        session.requestReopenedDiskComparison(freshChange.id)
        #expect(session.comparisonRequestID == nil)
    }

    @Test func selectingAReplacedPathDoesNotCreateAnotherWritableTab() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: fixture.recoveryDirectory))
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        session.applyCommittedSource("手元の推敲", to: id)
        await queue.waitForCurrentWorker()
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let changed = Data("外部で差し替えた本文".utf8)
        try changed.write(to: fixture.file, options: .atomic)
        let replacement = try await SelectedTextFile.read(from: fixture.file)
        try #require(replacement.workspaceTabFingerprint != baseline.workspaceTabFingerprint)
        session.newTab()
        let selected = session.tabs.selectedID
        let ids = session.tabs.tabs.map(\.id)
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request) { _ in
            SelectedOpenAccess(url: fixture.file, needsStop: false)
        }
        #expect(session.tabs.selectedID == selected)
        #expect(session.tabs.tabs.map(\.id) == ids)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try Data(contentsOf: fixture.file) == changed)
        #expect(session.fileNotice?.contains("比較") == true)
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func explicitlyOpenedLegacyOriginalKeepsItsEncodingOnSuccessAndRejectsLoss(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = Data(encoding == .shiftJIS ? [0x93, 0xFA, 0x0D, 0x0A, 0x23, 0x0A] : [0xC6, 0xFC, 0x0D, 0x0A, 0x23, 0x0A])
        let kanji = Data(encoding == .shiftJIS ? [0x96, 0x7B] : [0xCB, 0xDC])
        try original.write(to: fixture.file, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let previous = session.tabs.selectedID
        session.requestOpenForEditing(legacyEncoding: encoding)
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { requested in
            #expect(requested == encoding)
            return SelectedOpenAccess(url: fixture.file)
        })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.id != previous && !tab.isReadOnly)
        #expect(tab.originalSaveBaseline?.format.encoding == .legacyJapanese(encoding))
        #expect(tab.document.source.utf8.elementsEqual("日\r\n#\n".utf8))
        #expect(!session.canSaveOriginal)
        #expect(try Data(contentsOf: fixture.file) == original)

        let edited = "日\r\n#\n本\r"
        let expected = original + kanji + Data([0x0D])
        session.applyCommittedSource(edited, to: tab.id)
        let first = try #require(session.requestOriginalSave())
        await first.value
        #expect(try Data(contentsOf: fixture.file) == expected)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.format.encoding == .legacyJapanese(encoding))
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == expected)
        #expect(!session.canSaveOriginal)

        let unencodable = edited + "🌸"
        session.applyCommittedSource(unencodable, to: tab.id)
        let second = try #require(session.requestOriginalSave())
        await second.value
        #expect(try Data(contentsOf: fixture.file) == expected)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == expected)
        #expect(session.tabs.selectedTab?.document.source == unencodable)
        let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
        #expect(try await store.drafts() == [draft])
        #expect(session.canSaveCopy)
        let notice = try #require(session.fileNotice)
        #expect(notice.contains(encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"))
        #expect(notice.contains("UTF-8"))
    }

    @Test func editableEncodingMenuKeepsReadOnlyActionsAndRequiresAnActiveWindow() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: fixture.recoveryDirectory))
        let delegate = ScratchApplicationDelegate(source: "合成原稿", recovery: queue)
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let file = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        let encodings = try #require(file.item(withTitle: "文字コードを指定して開く")?.submenu)
        for name in ["Shift-JIS", "EUC-JP"] {
            let editable = try #require(encodings.item(withTitle: "\(name)で編集用に開く…"))
            let readOnly = try #require(encodings.item(withTitle: "\(name)で開く（読み取り専用）…"))
            let action = try #require(editable.action)
            #expect(action != readOnly.action)
            #expect(editable.target === delegate)
            #expect(editable.keyEquivalent.isEmpty)
            #expect(!delegate.validateMenuItem(editable))
            _ = delegate.perform(action, with: editable)
            #expect(session.openRequest == nil)
        }
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func editableLegacyOpenDoesNotFallBackToUnicode(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: fixture.recoveryDirectory))
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let previous = session.tabs.selectedID
        session.requestOpenForEditing(legacyEncoding: encoding)
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { requested in
            #expect(requested == encoding)
            return SelectedOpenAccess(url: fixture.file)
        })
        #expect(session.tabs.selectedID == previous)
        #expect(session.tabs.tabs.count == 1)
        #expect(session.fileNotice != nil)
        #expect(!session.canSaveOriginal)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
    }

    @Test func shiftJISCanFitOnDiskWhileTheNextEditExceedsTheRecoveryBudget() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = fixture.directory.appending(path: "synthetic.txt")
        // A halfwidth katakana is one byte in Shift-JIS but three in recovery's UTF-8.
        let limit = 16 * 1024 * 1024
        let line = String(repeating: "ｶ", count: 128) + "\n"
        let lines = (limit - 1) / line.utf8.count
        let remainder = limit - 1 - lines * line.utf8.count
        let base = String(repeating: line, count: lines) + String(repeating: "ｶ", count: remainder / 3)
            + String(repeating: "A", count: remainder % 3)
        let original = try #require(base.data(using: .shiftJIS))
        try original.write(to: file, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(file, in: session, legacyEncoding: .shiftJIS)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(base.utf8) == true)

        let atLimit = base + "C"
        try #require(atLimit.utf8.count == limit)
        session.applyCommittedSource(atLimit, to: id)
        let checkpoint = try #require(session.tabs.recoveryDraft(for: id))
        await queue.waitForCurrentWorker()
        try #require(queue.hasCheckpointed(checkpoint))

        let overLimit = atLimit + "D"
        try #require(overLimit.utf8.count == limit + 1)
        try #require(original.count + 2 < SelectedTextFile.byteLimit)
        session.applyCommittedSource(overLimit, to: id)
        let newer = try #require(session.tabs.recoveryDraft(for: id))
        await queue.waitForCurrentWorker()
        #expect(!queue.hasCheckpointed(newer))
        let save = try #require(session.requestOriginalSave(write: unexpectedWriter))
        await save.value
        await queue.waitForCurrentWorker()

        let originalUnchanged = try Data(contentsOf: file) == original
        let draftUnchanged = try await store.drafts() == [checkpoint]
        let newerEditRetained = session.tabs.selectedTab?.document.source.utf8.elementsEqual(overLimit.utf8)
        #expect(originalUnchanged)
        #expect(draftUnchanged)
        #expect(newerEditRetained == true)
        #expect(session.fileNotice?.contains("この版を復旧用に退避できなかった") == true)
        #expect(session.canSaveCopy)
    }

    @Test func unsupportedOriginalMetadataKeepsDraftAndOffersSaveAs() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = Data("原稿\r\n".utf8)
        try original.write(to: fixture.file, options: .withoutOverwriting)
        let attribute = Data("合成属性".utf8)
        let status = attribute.withUnsafeBytes {
            setxattr(fixture.file.path, "com.example.hazakura-synthetic", $0.baseAddress, $0.count, 0, 0)
        }
        try #require(status == 0)
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "合成原稿", recovery: RecoveryCheckpointQueue(store: store))
        let id = try await openForEditing(fixture.file, in: session)
        let edited = "編集した原稿\r\n"
        session.applyCommittedSource(edited, to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let save = try #require(session.requestOriginalSave())
        await save.value

        #expect(try Data(contentsOf: fixture.file) == original)
        #expect(try await store.drafts() == [draft])
        #expect(session.tabs.selectedTab?.document.source == edited)
        #expect(session.fileNotice?.contains("属性やアクセス権") == true)
        #expect(session.fileNotice?.contains("別名で保存") == true)
        #expect(session.canSaveCopy)
    }

    @Test func aPDFHeaderWrittenIntoPlainTextDoesNotReplaceTheOriginal() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = fixture.directory.appending(path: "Makefile")
        let original = Data("target:\r\n\ttrue\n".utf8)
        try original.write(to: file, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(file, in: session)
        let edited = "%PDF-1.7\n説明"
        session.applyCommittedSource(edited, to: id)
        let save = try #require(session.requestOriginalSave())
        await save.value

        #expect(try Data(contentsOf: file) == original)
        #expect(session.tabs.selectedTab?.document.source == edited)
        #expect(session.canSaveOriginal)
        #expect(session.fileNotice?.contains("PDF") == true)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        #expect(try await store.drafts() == [draft])
    }

    @Test func exactRecoveryPrecedesTheRealWriterAndVerifiedSaveClearsDirtyState() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        #expect(session.canSaveOriginal == false)
        #expect(session.requestOriginalSave() == nil)

        let edited = "# か\u{3099}\r\n次の行\n末尾\r"
        // Seed a committed model revision without the ordinary background enqueue so only
        // the explicit save can make this exact draft appear on disk.
        let committed = session.tabs.applyCommittedSource(edited, to: id)
        let draft = try #require(committed)
        #expect(try await store.drafts().isEmpty)
        let otherDraft = RecoveryDraft(id: UUID(), revision: 1, source: "別の復旧記録\n")
        try await store.checkpoint(otherDraft)
        #expect(session.canSaveOriginal)
        #expect(session.canSaveCopy && session.canExport)
        let started = session.requestOriginalSave(write: { attempt, url in
            try #require(attempt.documentID == id && attempt.draft == draft)
            try #require(url == fixture.file)
            let reopened = DraftRecoveryStore(directory: fixture.recoveryDirectory)
            let persisted = try await reopened.drafts()
            #expect(persisted.count == 2)
            #expect(persisted.contains(draft))
            #expect(persisted.contains(otherDraft))
            #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
            expectOtherOperationsBlocked(in: session)
            return try await OriginalFileWriter.save(attempt, at: url)
        })
        let save = try #require(started)
        // This assertion has no actor hop: reservation must precede the returned task's work.
        expectOtherOperationsBlocked(in: session)
        await save.value

        let expected = fixture.bom + Data(edited.utf8)
        #expect(try Data(contentsOf: fixture.file) == expected)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.document.revision == draft.revision)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == expected)
        #expect(session.tabs.recoveryDraft(for: id) == nil)
        #expect(try await store.drafts() == [otherDraft])
        #expect(!queue.hasCheckpointed(draft))
        #expect(session.canSaveOriginal == false)
        #expect(session.canSaveCopy && session.canExport)
        #expect(session.isSavingOriginal == false && session.isBusy == false)
        #expect(session.fileNotice != nil)
        let other = try #require(session.tabs.tabs.first?.id)
        session.selectTab(other)
        #expect(session.fileNotice == nil)
        session.selectTab(id)

        // The default writer must reuse the newly verified baseline, not the opened version.
        let nextSource = edited + "追記"
        session.applyCommittedSource(nextSource, to: id)
        #expect(session.fileNotice == nil)
        #expect(session.canSaveOriginal)
        let next = try #require(session.requestOriginalSave())
        await next.value
        await queue.waitForCurrentWorker()
        #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(nextSource.utf8))
        #expect(session.tabs.recoveryDraft(for: id) == nil)
        #expect(session.canSaveOriginal == false)
    }

    @Test(arguments: [false, true])
    func verifiedSaveRemainsSuccessfulWhenCleanupCannotRemoveTheCheckpoint(_ storeFailure: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { try await store.checkpoint($0) },
            candidates: { try await store.drafts() },
            discardConfirmed: { _ in Issue.record("Save cleanup must not use broad discard consent.") },
            discardExact: {
                if storeFailure { throw DraftRecoveryStore.StoreError.ioFailure }
                return try await store.discard($0)
            }
        ))
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let edited = "か\u{3099}\r\n"
        let committed = session.tabs.applyCommittedSource(edited, to: id)
        let draft = try #require(committed)
        let otherBytes = RecoveryDraft(id: draft.id, revision: draft.revision, source: "が\r\n")
        try #require(otherBytes != draft)
        let started = session.requestOriginalSave { attempt, url in
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            if !storeFailure {
                try #require(try await store.discard(draft))
                try await store.checkpoint(otherBytes)
            }
            return receipt
        }
        let save = try #require(started)
        await save.value

        #expect(try await store.drafts() == [storeFailure ? draft : otherBytes])
        #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(edited.utf8))
        #expect(session.tabs.recoveryDraft(for: id) == nil)
        let notice = try #require(session.fileNotice)
        #expect(notice.contains("原本に保存しました。"))
        #expect(notice.contains("復旧記録が残っている場合があります") == storeFailure)
    }

    @Test func savedCheckpointCleanupDoesNotRetryAFailedLaterEdit() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let savedSource = "原本に保存する本文\r\n"
        let laterSource = "復旧用の再試行が必要な本文\n"
        let laterWrites = LaterCheckpointAttempts()
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { draft in
                if draft.source == laterSource, await laterWrites.isFirstAttempt() {
                    throw DraftRecoveryStore.StoreError.ioFailure
                }
                try await store.checkpoint(draft)
            },
            candidates: { try await store.drafts() },
            discardConfirmed: { try await store.discardConfirmed($0) },
            discardExact: { try await store.discard($0) }
        ))
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let committed = session.tabs.applyCommittedSource(savedSource, to: id)
        let saved = try #require(committed)
        let started = session.requestOriginalSave { attempt, url in
            session.applyCommittedSource(laterSource, to: id)
            await queue.waitForCurrentWorker()
            #expect(queue.canRetryFailedCheckpoints)
            return try await OriginalFileWriter.save(attempt, at: url)
        }
        let save = try #require(started)
        await save.value
        await queue.waitForCurrentWorker()

        #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(savedSource.utf8))
        #expect(try await store.drafts() == [saved])
        #expect(queue.canRetryFailedCheckpoints)
        #expect(await laterWrites.count == 1)
        let later = try #require(session.tabs.recoveryDraft(for: id))
        #expect(later.source == laterSource)
        queue.retryFailedCheckpoints()
        await queue.waitForCurrentWorker()
        #expect(await laterWrites.count == 2)
        #expect(try await store.drafts() == [later])
    }

    private actor LaterCheckpointAttempts {
        private(set) var count = 0

        func isFirstAttempt() -> Bool {
            count += 1
            return count == 1
        }
    }

    @Test func savingTheOriginalBytesAgainRetiresOnlyThatRecoveryRevision() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let opened = try #require(session.tabs.selectedTab?.document.source)
        session.applyCommittedSource(opened + "追記", to: id)
        session.applyCommittedSource(opened, to: id)
        let saved = try #require(session.tabs.recoveryDraft(for: id))
        let started = session.requestOriginalSave { attempt, url in
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            guard case .unchanged = receipt.outcome else {
                Issue.record("Expected byte-identical original, not a replacement.")
                return receipt
            }
            return receipt
        }
        let save = try #require(started)
        await save.value

        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(try await store.drafts().isEmpty)
        #expect(!queue.hasCheckpointed(saved))
        #expect(session.tabs.recoveryDraft(for: id) == nil)
    }

    enum UnacceptedSave: CaseIterable, Sendable {
        case conflict, writeFailure, unrelatedReceipt, modelRejected, detached
    }

    @Test(arguments: UnacceptedSave.allCases)
    func anUnacceptedSaveLeavesItsExactCheckpoint(_ scenario: UnacceptedSave) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let window = scenario == .detached
            ? NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true) : nil
        session.window = window
        let id = try await openForEditing(fixture.file, in: session)
        let beforeEdit = session.tabs
        let differentSource = "同じ版番号の異なる本文\n"
        let committed = session.tabs.applyCommittedSource("確定した試験用原稿\n", to: id)
        let saved = try #require(committed)
        let outside = Data("別プロセスの更新\n".utf8)
        let started = session.requestOriginalSave { attempt, url in
            switch scenario {
            case .conflict:
                try outside.write(to: url)
                return try await OriginalFileWriter.save(attempt, at: url)
            case .writeFailure:
                throw OriginalFileWriter.SaveError.accessDenied
            case .unrelatedReceipt:
                let other = try #require(session.tabs.prepareOriginalSave(for: id))
                return try await OriginalFileWriter.save(other, at: url)
            case .modelRejected:
                let receipt = try await OriginalFileWriter.save(attempt, at: url)
                var changed = beforeEdit
                let revision = changed.applyCommittedSource(differentSource, to: id)
                #expect(revision?.revision == saved.revision)
                session.tabs = changed
                return receipt
            case .detached:
                let receipt = try await OriginalFileWriter.save(attempt, at: url)
                try #require(session.window === window && window != nil)
                session.window = nil
                return receipt
            }
        }
        let save = try #require(started)
        await save.value

        #expect(try await store.drafts() == [saved])
        #expect(queue.hasCheckpointed(saved))
        let live = try #require(session.tabs.recoveryDraft(for: id))
        let expectedLive = scenario == .modelRejected
            ? RecoveryDraft(id: saved.id, revision: saved.revision, source: differentSource) : saved
        #expect(live == expectedLive)
        if scenario == .modelRejected {
            #expect(session.fileNotice?.contains("保存後の状態を確認できません") == true)
        }
        switch scenario {
        case .conflict: #expect(try Data(contentsOf: fixture.file) == outside)
        case .writeFailure: #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        case .unrelatedReceipt, .modelRejected, .detached:
            #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(saved.source.utf8))
        }
    }

    @Test func anAcknowledgedRevisionStillRequiresExactStoredBytes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        session.applyCommittedSource("が\r\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        await queue.waitForCurrentWorker()
        try #require(queue.hasCheckpointed(draft))
        try #require(try await store.drafts() == [draft])

        // Leave the queue's acknowledgment untouched, but change the actual persisted bytes.
        let different = RecoveryDraft(id: draft.id, revision: draft.revision, source: "か\u{3099}\r\n")
        try #require(different != draft)
        try #require(try await store.discard(draft))
        try await store.checkpoint(different)
        let started = session.requestOriginalSave(write: unexpectedWriter)
        let save = try #require(started)
        await save.value

        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(try await store.drafts() == [different])
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(session.fileNotice != nil)
        #expect(session.isSavingOriginal == false && session.isBusy == false)
    }

    enum CheckpointInterruption: CaseIterable, Sendable {
        case newerNativeCommit, cancelTask, cancelCommand, backendFailure
    }

    @Test(arguments: CheckpointInterruption.allCases)
    func checkpointInterruptionDoesNotReachTheWriter(_ interruption: CheckpointInterruption) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let entered = AsyncStream<RecoveryDraft>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = AsyncStream<Void>.makeStream()
        defer { entered.continuation.finish(); release.continuation.finish() }
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { draft in
                // A successful checkpoint may have committed by the time cancellation is
                // observed. Gate its return, not just the start of disk I/O.
                if interruption != .backendFailure { try await store.checkpoint(draft) }
                entered.continuation.yield(draft)
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
                if interruption == .backendFailure { throw DraftRecoveryStore.StoreError.ioFailure }
            },
            candidates: { try await store.drafts() },
            discardConfirmed: { try await store.discardConfirmed($0) }
        ))
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        // Isolate the save's own checkpoint from the normal edit worker.
        let committed = session.tabs.applyCommittedSource("保存要求時の原稿\r\n", to: id)
        let captured = try #require(committed)
        let started = session.requestOriginalSave(write: unexpectedWriter)
        let save = try #require(started)
        var checkpoints = entered.stream.makeAsyncIterator()
        try #require(await checkpoints.next() == captured)
        expectOtherOperationsBlocked(in: session)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)

        switch interruption {
        case .newerNativeCommit:
            // Simulate a late committed-source callback from the native editor, without a window.
            session.applyCommittedSource("後から確定した本文\n", to: id)
        case .cancelTask:
            save.cancel()
            #expect(save.isCancelled)
        case .cancelCommand:
            let request = try #require(session.cancellableOriginalSaveID)
            session.cancelOriginalSave(UUID())
            #expect(!save.isCancelled)
            session.cancelOriginalSave(request)
            #expect(save.isCancelled)
            #expect(session.cancellableOriginalSaveID == nil)
            #expect(session.isSavingOriginal)
        case .backendFailure:
            break
        }
        release.continuation.finish()
        await save.value
        await queue.waitForCurrentWorker()

        let live = try #require(session.tabs.recoveryDraft(for: id))
        if interruption == .newerNativeCommit {
            #expect(live.revision > captured.revision)
            #expect(live.source.utf8.elementsEqual("後から確定した本文\n".utf8))
        } else {
            #expect(live == captured)
        }
        #expect(try await store.drafts() == (interruption == .backendFailure ? [] : [live]))
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == fixture.originalBytes)
        #expect(session.fileNotice != nil)
        #expect(session.isSavingOriginal == false && session.isBusy == false)
        #expect(session.canSaveCopy && session.canExport)
        if interruption == .backendFailure {
            let target = try #require(session.recoveryCopyTarget)
            session.requestRecoveryCopy(target)
            let request = try #require(session.saveCopyRequest)
            let copy = fixture.file.deletingLastPathComponent().appendingPathComponent("救出.md")
            await session.writeRequestedCopy(request.id, to: copy)
            #expect(try await SelectedTextFile.read(from: copy).source == captured.source)
            #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
            #expect(session.tabs.selectedTab?.isDirty == true)
        } else {
            #expect(session.recoveryCopyTarget == nil)
        }
    }

    @Test(arguments: [false, true])
    func writingAnEarlierRevisionNeverLosesLaterEditsAndConflictsNeverOverwrite(_ conflict: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "合成原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let originalVersion = session.tabs.selectedTab?.originalSaveBaseline?.version
        let first = "保存対象\r\n"
        let later = "書込みの間に確定した本文\n"
        let outside = Data("外部からの変更\n".utf8)
        session.applyCommittedSource(first, to: id)
        let requested = session.requestOriginalSave { attempt, url in
            #expect(session.cancellableOriginalSaveID == nil)
            session.applyCommittedSource(later, to: id)
            if conflict { try outside.write(to: url) }
            return try await OriginalFileWriter.save(attempt, at: url)
        }
        let save = try #require(requested)
        await save.value
        await queue.waitForCurrentWorker()
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        #expect(draft.source == later)
        #expect(try await store.drafts() == [draft])
        #expect(try Data(contentsOf: fixture.file) == (conflict ? outside : fixture.bom + Data(first.utf8)))
        let version = session.tabs.selectedTab?.originalSaveBaseline?.version
        #expect((version == originalVersion) == conflict)
        if conflict {
            #expect(session.selectedOriginalSaveConflict != nil)
        } else {
            #expect(session.selectedOriginalSaveConflict == nil)
            #expect(session.fileNotice?.contains("その後の入力は未保存") == true)
        }
        #expect(session.canCompareOriginal)
    }

    @Test func openingLatestAfterConflictPreservesTheDraftAndOnlyTheNewTabSavesTheOriginal() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別原稿", recovery: queue)
        let oldID = try await openForEditing(fixture.file, in: session)
        let draftText = "手元の原稿\r\n"
        session.applyCommittedSource(draftText, to: oldID)
        try Data("外部の変更1\n".utf8).write(to: fixture.file)
        let save = try #require(session.requestOriginalSave())
        await save.value
        let conflict = try #require(session.selectedOriginalSaveConflict)
        let draft = try #require(session.tabs.recoveryDraft(for: oldID))
        let latest = Data("外部の変更2\r\n".utf8)
        try latest.write(to: fixture.file)

        session.performOriginalSaveConflictAction(.openLatest, conflictID: conflict.id)
        let request = try #require(session.openRequest)
        await session.openLatestAfterConflict(request)
        let latestID = try #require(session.tabs.selectedID)
        #expect(latestID != oldID)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == latest)
        #expect(session.tabs.selectedTab?.isDirty == false)
        #expect(try Data(contentsOf: fixture.file) == latest)
        #expect(session.tabs.recoveryDraft(for: oldID) == draft)
        #expect(try await store.drafts() == [draft])

        session.selectTab(oldID)
        #expect(session.tabs.selectedTab?.document.source == draftText)
        #expect(session.tabs.selectedTab?.copyOrigin?.baseline.originalBytes == fixture.originalBytes)
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
        #expect(session.selectedOriginalSaveConflict == nil && !session.canSaveOriginal)
        session.selectTab(latestID)
        let revised = "最新版から編集\r\n"
        session.applyCommittedSource(revised, to: latestID)
        let saveLatest = try #require(session.requestOriginalSave())
        await saveLatest.value
        #expect(try Data(contentsOf: fixture.file) == Data(revised.utf8))
        #expect(try await store.drafts() == [draft])
    }

    @Test(arguments: [false, true])
    func cancelledOrReplacedConflictReadKeepsTheExistingBinding(replaced: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別原稿", recovery: RecoveryCheckpointQueue(store: store))
        let oldID = try await openForEditing(fixture.file, in: session)
        let ids = session.tabs.tabs.map(\.id)
        let draftText = "手元の原稿\r\n"
        session.applyCommittedSource(draftText, to: oldID)
        try Data("外部の変更\n".utf8).write(to: fixture.file)
        let save = try #require(session.requestOriginalSave())
        await save.value
        let conflict = try #require(session.selectedOriginalSaveConflict)
        let draft = try #require(session.tabs.recoveryDraft(for: oldID))
        let external = Data("外部の変更\n".utf8)

        session.performOriginalSaveConflictAction(.openLatest, conflictID: conflict.id)
        let request = try #require(session.openRequest)
        if replaced {
            try external.write(to: fixture.file, options: .atomic)
            await session.openLatestAfterConflict(request)
            #expect(session.fileNotice != nil)
        } else {
            await session.openLatestAfterConflict(request) { url, _ in
                let result = try await SelectedTextFile.read(from: url)
                session.cancelOpenRead(request)
                return result
            }
        }
        #expect(session.openRequest == nil && !session.isBusy)
        #expect(session.tabs.tabs.map(\.id) == ids && session.tabs.selectedID == oldID)
        #expect(session.selectedOriginalSaveConflict?.id == conflict.id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == fixture.originalBytes)
        #expect(session.tabs.recoveryDraft(for: oldID) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(try Data(contentsOf: fixture.file) == external)
    }

    @Test func conflictActionsKeepTheLiveDraftAndReviewDiskInASeparateTab() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別原稿", recovery: queue)
        let sibling = try #require(session.tabs.selectedID)
        let id = try await openForEditing(fixture.file, in: session)
        let outside = Data("外部で変更した本文\n".utf8)
        session.applyCommittedSource("手元の原稿\r\n", to: id)
        try outside.write(to: fixture.file)
        let save = try #require(session.requestOriginalSave())
        await save.value
        let conflict = try #require(session.selectedOriginalSaveConflict)
        #expect(session.canSaveOriginal)

        session.selectTab(sibling)
        #expect(session.selectedOriginalSaveConflict == nil)
        session.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
        session.performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
        #expect(session.comparisonRequestID == nil && session.firstSaveRequest == nil)
        session.selectTab(id)
        session.applyCommittedSource("競合後も編集を続けた本文\r\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))

        session.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
        let cancelledComparison = try #require(session.comparisonRequestID)
        session.cancelOriginalComparison(cancelledComparison)
        #expect(session.selectedOriginalSaveConflict?.id == conflict.id)

        let later = Data("さらに外部で追記\n".utf8)
        let handle = try FileHandle(forWritingTo: fixture.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: later)
        try handle.close()
        session.tabs.setComposing(true, in: id)
        session.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
        #expect(session.comparisonRequestID == nil)
        session.tabs.setComposing(false, in: id)
        session.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
        let comparison = try #require(session.comparisonRequestID)
        await session.readOriginalComparison(comparison) { _ in
            Issue.record("Comparing the same authorized original must not ask for another selection.")
            return nil
        }
        let report = try #require(session.comparisonReport)
        #expect(report.initialSheetDiffPair == .baselineToDisk)
        #expect(report.comparison.diskStatus == .modified)
        #expect(report.comparison.disk.originalBytes == outside + later)
        #expect(report.comparison.draftSource == draft.source)
        let opened = session.openComparedDisk(comparison)
        let diskID = try #require(opened)
        #expect(diskID != id && session.tabs.selectedTab?.isReadOnly == true)
        #expect(session.tabs.selectedTab?.document.source == "外部で変更した本文\nさらに外部で追記\n")
        #expect(session.selectedOriginalSaveConflict == nil)

        session.selectTab(id)
        #expect(session.selectedOriginalSaveConflict?.id == conflict.id)
        session.tabs.setComposing(true, in: id)
        session.performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
        #expect(session.firstSaveRequest == nil)
        session.tabs.setComposing(false, in: id)
        session.performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
        let cancelledSaveAs = try #require(session.firstSaveRequest)
        session.cancelFirstSave(cancelledSaveAs.id)
        #expect(session.selectedOriginalSaveConflict?.id == conflict.id)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == fixture.originalBytes)

        let retry = try #require(session.requestOriginalSave())
        await retry.value
        let latestConflict = try #require(session.selectedOriginalSaveConflict)
        #expect(latestConflict.id != conflict.id)
        session.performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
        #expect(session.firstSaveRequest == nil)

        // The existing File menu copy command is still non-retargeting.
        session.requestSaveCopy()
        let copy = try #require(session.saveCopyRequest)
        let destination = fixture.directory.appending(path: "conflict-copy.txt")
        await session.writeRequestedCopy(copy.id, to: destination)
        await queue.waitForCurrentWorker()
        #expect(try Data(contentsOf: destination) == fixture.bom + Data(draft.source.utf8))
        #expect(try Data(contentsOf: fixture.file) == outside + later)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == fixture.originalBytes)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(session.selectedOriginalSaveConflict?.id == latestConflict.id)
    }

    @Test func conflictComparisonDoesNotAskForSelectionWhenTheOriginalIsNotDownloaded() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        session.applyCommittedSource("未保存の推敲\r\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let append = Data("外部からの追記\n".utf8)
        do {
            let handle = try FileHandle(forWritingTo: fixture.file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: append)
        }
        let disk = try await SelectedTextFile.read(from: fixture.file)
        try #require(disk.identity == baseline.identity)
        try #require(disk.originalBytes == fixture.originalBytes + append)
        await (try #require(session.requestOriginalSave())).value
        let conflict = try #require(session.selectedOriginalSaveConflict)
        session.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
        let request = try #require(session.comparisonRequestID)

        var retainedReads: [URL] = []
        var pickerCalls = 0
        var comparisonCalls = 0
        await session.readOriginalComparison(request, using: { _ in
            pickerCalls += 1
            return nil
        }, compare: { baseline, disk, draft in
            comparisonCalls += 1
            return OriginalFileComparison(baseline: baseline, disk: disk, draftSource: draft)
        }, readLatest: { url, _ in
            retainedReads.append(url)
            throw SelectedTextFile.ReadError.notDownloaded
        })

        #expect(retainedReads == [fixture.file])
        #expect(pickerCalls == 0 && comparisonCalls == 0)
        #expect(session.fileNotice?.contains("Finder") == true)
        #expect(session.comparisonRequestID == nil && session.comparisonReport == nil)
        #expect(session.selectedOriginalSaveConflict?.id == conflict.id)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(try Data(contentsOf: fixture.file) == disk.originalBytes)
    }

    @Test func conflictComparisonRequiresExplicitSelectionForAReplacement() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        session.applyCommittedSource("未保存の推敲\r\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let replacement = Data("別実体の原稿\n".utf8)
        try replacement.write(to: fixture.file, options: .atomic)
        let disk = try await SelectedTextFile.read(from: fixture.file)
        try #require(disk.identity != baseline.identity)
        await (try #require(session.requestOriginalSave())).value
        let conflict = try #require(session.selectedOriginalSaveConflict)

        session.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
        var pickerCalls = 0
        await session.readOriginalComparison(try #require(session.comparisonRequestID)) { _ in
            pickerCalls += 1
            return nil
        }
        #expect(pickerCalls == 1 && session.comparisonReport == nil)
        #expect(session.selectedOriginalSaveConflict?.id == conflict.id)

        session.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
        await session.readOriginalComparison(try #require(session.comparisonRequestID)) { _ in
            pickerCalls += 1
            return disk
        }
        let report = try #require(session.comparisonReport)
        #expect(pickerCalls == 2)
        #expect(report.comparison.diskStatus == .differentIdentity)
        #expect(report.comparison.disk.originalBytes == replacement)
        #expect(!session.canOpenComparedDisk(report.id))
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect(try Data(contentsOf: fixture.file) == replacement)
    }

    @Test(arguments: [false, true])
    func conflictSaveAsRebindsOnlyAfterVerifiedPublication(existingDestination: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        session.applyCommittedSource("下書きの本文\r\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let outside = fixture.bom + Data("別のアプリで更新\r\n".utf8)
        try outside.write(to: fixture.file)
        let save = try #require(session.requestOriginalSave())
        await save.value
        let conflict = try #require(session.selectedOriginalSaveConflict)
        let tabIDs = session.tabs.tabs.map(\.id)
        let destination = fixture.directory.appending(path: "renamed.md")
        let existing = Data("既存の別原稿".utf8)
        if existingDestination { try existing.write(to: destination) }

        session.performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
        let request = try #require(session.firstSaveRequest)
        #expect(request.attempt.documentID == id)
        #expect(request.language == conflict.language)
        #expect(request.attempt.source == draft.source)
        #expect(session.saveCopyRequest == nil)
        await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(url: destination))
        await queue.waitForCurrentWorker()

        #expect(try Data(contentsOf: fixture.file) == outside)
        #expect(session.tabs.tabs.map(\.id) == tabIDs)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.document.source == draft.source)
        if existingDestination {
            #expect(try Data(contentsOf: destination) == existing)
            #expect(session.selectedOriginalSaveConflict?.id == conflict.id)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == fixture.originalBytes)
            #expect(session.tabs.recoveryDraft(for: id) == draft)
            #expect(try await store.drafts() == [draft])
        } else {
            #expect(try Data(contentsOf: destination) == fixture.bom + Data(draft.source.utf8))
            #expect(session.selectedOriginalSaveConflict == nil)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.name == "renamed.md")
            #expect(session.tabs.recoveryDraft(for: id) == nil)
            #expect(try await store.drafts().isEmpty)
            session.performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
            #expect(session.firstSaveRequest == nil)
            let updated = draft.source + "続き\n"
            session.applyCommittedSource(updated, to: id)
            let nextSave = try #require(session.requestOriginalSave())
            await nextSave.value
            #expect(try Data(contentsOf: destination) == fixture.bom + Data(updated.utf8))
            #expect(try Data(contentsOf: fixture.file) == outside)
        }
    }

    @Test(arguments: [false, true])
    func saveBeforeExitRepliesOnlyAfterOriginalSaveIsVerified(conflict: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別の原稿", recovery: RecoveryCheckpointQueue(store: store))
        let id = try await openForEditing(fixture.file, in: session)
        let edited = "手元の原稿\r\n"
        let external = Data("外部の原稿\r\n".utf8)
        session.applyCommittedSource(edited, to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        if conflict { try external.write(to: fixture.file) }
        var replies: [Bool] = []
        let targets = try #require(session.exitSaveTargets)
        let task = try #require(session.saveDraftsBeforeExit(targets) { replies.append($0) })
        #expect(replies.isEmpty)
        await task.value
        #expect(replies == [!conflict])
        #expect(session.tabs.selectedID == id && session.tabs.tabs.count == 2)
        #expect(session.tabs.selectedTab?.document.source == edited)
        #expect((session.selectedOriginalSaveConflict != nil) == conflict)
        let expectedBytes = conflict ? external : fixture.bom + Data(edited.utf8)
        #expect(try Data(contentsOf: fixture.file) == expectedBytes)
        #expect(try await store.drafts() == (conflict ? [draft] : []))
    }

    @Test(.timeLimit(.minutes(1)))
    func batchExitStopsAtAnOriginalConflictWithoutUndoingAnEarlierSave() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "", recovery: queue)
        let first = try #require(session.tabs.selectedID)
        session.applyCommittedSource("先に保存\r\n", to: first)
        let original = try await openForEditing(fixture.file, in: session)
        session.applyCommittedSource("手元\n", to: original)
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.applyCommittedSource("まだ保存しない\n", to: last)
        let external = Data("外部の変更\n".utf8)
        try external.write(to: fixture.file)

        let targets = try #require(session.exitSaveTargets)
        let reply = AsyncStream<Bool>.makeStream()
        session.saveDraftsBeforeExit(targets) {
            reply.continuation.yield($0)
            reply.continuation.finish()
        }
        let request = try #require(session.firstSaveRequest)
        #expect(request.attempt.documentID == first)
        let newFile = fixture.directory.appending(path: "first.md")
        await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(url: newFile, needsStop: false))
        var iterator = reply.stream.makeAsyncIterator()
        #expect(await iterator.next() == false)
        #expect(session.tabs.selectedID == original && session.selectedOriginalSaveConflict != nil)
        #expect(session.firstSaveRequest == nil && session.exitNotice != nil && !session.isBusy)
        #expect(try Data(contentsOf: fixture.file) == external)
        #expect(try Data(contentsOf: newFile) == Data("先に保存\r\n".utf8))
        #expect(session.tabs.recoveryDrafts.map(\.source) == ["手元\n", "まだ保存しない\n"])
        await queue.waitForCurrentWorker()
        let persisted = try await store.drafts()
        #expect(persisted.count == 2 && session.tabs.recoveryDrafts.allSatisfy { persisted.contains($0) })
    }

    @Test(.timeLimit(.minutes(1)), arguments: [OriginalFileWriter.SaveError.parentAccessDenied, .materializationUnavailable])
    func partialBatchSaveKeepsTheFailedOriginalCopyActionAvailable(_ failure: OriginalFileWriter.SaveError) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "", recovery: queue)
        _ = NSApplication.shared
        let window = RegrantTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
        session.window = window
        defer { withExtendedLifetime(window) {} }
        let first = try #require(session.tabs.selectedID)
        let firstSource = "先に保存\r\n"
        session.applyCommittedSource(firstSource, to: first)
        let original = try await openForEditing(fixture.file, in: session)
        let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        session.applyCommittedSource("手元の変更 か\u{3099}\r\n", to: original)
        let failedDraft = try #require(session.tabs.recoveryDraft(for: original))
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.applyCommittedSource("まだ保存しない\n", to: last)
        let lastDraft = try #require(session.tabs.recoveryDraft(for: last))
        let targets = try #require(session.exitSaveTargets)
        try #require(targets.map(\.id) == [first, original, last])

        var writes: [UUID] = []
        var replies: [Bool] = []
        session.saveDraftsBeforeExit(targets, writeOriginal: { attempt, url in
            writes.append(attempt.documentID)
            #expect(url == fixture.file && attempt.draft == failedDraft)
            throw failure
        }, reply: { replies.append($0) })
        let request = try #require(session.firstSaveRequest)
        try #require(request.attempt.documentID == first)
        let newFile = fixture.directory.appending(path: "first.md")
        await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(url: newFile, needsStop: false))
        await session.waitForCurrentOriginalSave()
        await queue.waitForCurrentWorker()

        #expect(replies == [false] && writes == [original])
        #expect(session.tabs.selectedID == original && session.firstSaveRequest == nil && !session.isBusy)
        #expect(try Data(contentsOf: newFile) == Data(firstSource.utf8))
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(session.fileNotice?.contains("途中まで保存しました") == true)
        if failure == .parentAccessDenied {
            #expect(session.fileNotice?.contains("[S06]") == true)
            let noticeID = try #require(session.originalSaveCopyNotice?.id)
            try #require(session.canRequestOriginalSaveCopy)
            session.requestOriginalSaveCopy(noticeID)
            let copy = try #require(session.saveCopyRequest)
            #expect(copy.documentID == original && copy.source.utf8.elementsEqual(failedDraft.source.utf8))
            session.requestOriginalSaveCopy(noticeID)
            #expect(session.saveCopyRequest?.id == copy.id)
            session.cancelSaveCopy(copy.id)
        } else {
            #expect(session.fileNotice?.contains("[S07]") == true)
            #expect(session.originalSaveCopyNotice == nil && session.canRequestOriginalSaveCopy == false)
            let noticeID = try #require(session.originalSaveFinderNotice?.id)
            try #require(session.canRevealOriginalSaveInFinder)
            var revealed: [URL] = []
            let selectInFinder: @MainActor (URL) -> Void = { revealed.append($0) }
            session.revealOriginalSaveInFinder(UUID(), selectInFinder: selectInFinder)
            #expect(revealed.isEmpty)
            session.revealOriginalSaveInFinder(noticeID, selectInFinder: selectInFinder)
            #expect(revealed == [fixture.file])
            session.selectTab(last)
            try #require(session.tabs.selectedID == last)
            session.selectTab(original)
            try #require(session.tabs.selectedID == original)
            #expect(session.originalSaveFinderNotice == nil)
            session.revealOriginalSaveInFinder(noticeID, selectInFinder: selectInFinder)
            #expect(revealed == [fixture.file])
        }

        #expect(session.saveCopyRequest == nil && session.firstSaveRequest == nil)
        #expect(session.tabs.selectedID == original && session.tabs.tabs.map(\.id) == [first, original, last])
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.recoveryDrafts == [failedDraft, lastDraft])
        let persisted = try await store.drafts()
        #expect(persisted.count == 2 && persisted.contains(failedDraft) && persisted.contains(lastDraft))
        #expect(try Data(contentsOf: newFile) == Data(firstSource.utf8))
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(replies == [false] && writes == [original])
    }

    @Test(arguments: [false, true])
    func verifiedOriginalSaveClosesOnlyTheConfirmedTab(byteIdentical: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別の原稿", recovery: queue)
        let siblingID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("残す別タブの本文\n", to: siblingID)
        let sibling = try #require(session.tabs.recoveryDraft(for: siblingID))
        await queue.waitForCurrentWorker()

        let id = try await openForEditing(fixture.file, in: session)
        let openedSource = try #require(session.tabs.selectedTab?.document.source)
        let edited = "# か\u{3099}\r\n追記\n末尾\r"
        // Leave the checkpoint to this save, not the normal edit worker.
        session.tabs.applyCommittedSource(edited, to: id)
        if byteIdentical { session.tabs.applyCommittedSource(openedSource, to: id) }
        let confirmed = try #require(session.tabs.recoveryDraft(for: id))
        let close = try #require(session.prepareTabClose())
        try #require(session.canSaveFromTabClose(close))

        let started = session.saveAndCloseTab(close) { attempt, url in
            try #require(attempt.documentID == id && attempt.draft == confirmed)
            #expect(try await store.drafts().contains(confirmed))
            #expect(session.tabs.selectedID == id)
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            #expect(session.tabs.selectedID == id, "The tab must remain open until the session accepts the receipt.")
            return receipt
        }
        let save = try #require(started)
        #expect(session.tabs.selectedID == id)
        await save.value

        #expect(try Data(contentsOf: fixture.file) == fixture.bom + Data(confirmed.source.utf8))
        #expect(session.tabs.tabs.map(\.id) == [siblingID])
        #expect(session.tabs.selectedID == siblingID)
        #expect(session.tabs.recoveryDraft(for: siblingID) == sibling)
        #expect(try await store.drafts() == [sibling])
        #expect(session.pendingDiscard == nil && session.isBusy == false)
    }

    @Test func originalSaveAndCloseDoesNotCloseOverNewerCommittedInput() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別の原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        let source = "か\u{3099}\r\n"
        let later = "が\r\n"
        let committed = session.tabs.applyCommittedSource(source, to: id)
        let captured = try #require(committed)
        let close = try #require(session.prepareTabClose())

        let started = session.saveAndCloseTab(close) { attempt, url in
            try #require(attempt.draft == captured)
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            // Deliver a native commit after publication but before the session receives the receipt.
            session.applyCommittedSource(later, to: id)
            return receipt
        }
        let save = try #require(started)
        await save.value
        await queue.waitForCurrentWorker()

        let live = try #require(session.tabs.recoveryDraft(for: id))
        #expect(live.revision > captured.revision)
        #expect(live.source.utf8.elementsEqual(later.utf8))
        #expect(try await store.drafts() == [live])
        let savedBytes = fixture.bom + Data(source.utf8)
        #expect(try Data(contentsOf: fixture.file) == savedBytes)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == savedBytes)
        #expect(session.canSaveOriginal)
    }

    @Test func cancelledAndStaleCloseTicketsCannotWriteTheOriginal() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別の原稿", recovery: queue)
        let id = try await openForEditing(fixture.file, in: session)
        session.applyCommittedSource("確認時の原稿\n", to: id)
        let cancelled = try #require(session.prepareTabClose())
        try #require(session.canSaveFromTabClose(cancelled))
        #expect(session.resolveTabDiscard(cancelled, discard: false) == nil)
        #expect(session.canSaveFromTabClose(cancelled) == false)
        let current = try #require(session.prepareTabClose())
        try #require(current != cancelled)
        let replay = session.saveAndCloseTab(cancelled, writeOriginal: unexpectedWriter)
        #expect(replay == nil)
        await replay?.value
        try #require(session.canSaveFromTabClose(current), "A cancelled request must not consume fresh consent.")

        session.applyCommittedSource("確認後に確定した本文\r\n", to: id)
        let later = try #require(session.tabs.recoveryDraft(for: id))
        #expect(session.canSaveFromTabClose(current) == false)
        let stale = session.saveAndCloseTab(current, writeOriginal: unexpectedWriter)
        #expect(stale == nil)
        await stale?.value
        await queue.waitForCurrentWorker()

        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDraft(for: id) == later)
        #expect(try await store.drafts() == [later])
    }

    @Test func closeSheetAllowsOfferingSaveButNotStartingIt() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別の原稿", recovery: queue)
        _ = NSApplication.shared
        let owner = SimulatedCloseSheetWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        owner.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { sheet.close(); owner.close() }
        session.window = owner
        let id = try await openForEditing(fixture.file, in: session)
        let committed = session.tabs.applyCommittedSource("確認時の原稿\n", to: id)
        let draft = try #require(committed)
        let close = try #require(session.prepareTabClose())
        owner.simulatedSheet = sheet

        #expect(session.canSaveFromTabClose(close))
        let blocked = session.saveAndCloseTab(close, writeOriginal: unexpectedWriter)
        #expect(blocked == nil)
        await blocked?.value
        owner.simulatedSheet = nil

        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts().isEmpty, "The blocked action must not begin save preparation.")
    }

    private final class SimulatedCloseSheetWindow: NSWindow {
        var simulatedSheet: NSWindow?
        override var attachedSheet: NSWindow? { simulatedSheet }
    }

    @Test(arguments: [false, true])
    func originalSaveAndCloseKeepsTheDraftAfterConflictOrWriteFailure(conflict: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別の原稿", recovery: RecoveryCheckpointQueue(store: store))
        let id = try await openForEditing(fixture.file, in: session)
        let committed = session.tabs.applyCommittedSource("手元の原稿\r\n", to: id)
        let draft = try #require(committed)
        let outside = Data("外部からの更新\n".utf8)
        let close = try #require(session.prepareTabClose())

        let started = session.saveAndCloseTab(close) { attempt, url in
            try #require(attempt.draft == draft)
            if conflict {
                try outside.write(to: url)
                return try await OriginalFileWriter.save(attempt, at: url)
            }
            throw OriginalFileWriter.SaveError.accessDenied
        }
        let save = try #require(started)
        await save.value

        #expect(try Data(contentsOf: fixture.file) == (conflict ? outside : fixture.originalBytes))
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == fixture.originalBytes)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await store.drafts() == [draft])
        #expect((session.selectedOriginalSaveConflict != nil) == conflict)
        if !conflict { #expect(session.fileNotice != nil) }
        #expect(session.pendingDiscard == nil && session.isBusy == false)
    }

    @Test func unverifiedOriginalSwapKeepsTheDraftAndBlocksRebinding() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let session = WorkspaceSession(source: "別の原稿", recovery: RecoveryCheckpointQueue(store: store))
        _ = NSApplication.shared
        let window = RegrantTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
        session.window = window
        defer { withExtendedLifetime(window) {} }
        let otherID = try #require(session.tabs.selectedID)
        let originalGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: originalGrant)
        let tab = try #require(session.tabs.selectedTab)
        let baseline = try #require(tab.originalSaveBaseline)
        try #require(baseline.hasObservedParent && originalGrant.access != nil)
        let tabIDs = session.tabs.tabs.map(\.id)
        let edited = "# か\u{3099}\r\n次の行\n"
        let publishedBytes = fixture.bom + Data(edited.utf8)
        let committed = session.tabs.applyCommittedSource(edited, to: tab.id)
        let draft = try #require(committed)
        let exitTargets = try #require(session.exitSaveTargets)
        let close = try #require(session.prepareTabClose())
        try #require(session.canSaveFromTabClose(close))

        var syncAttempts = [Int32]()
        var retainedDirectory: URL?
        let save = try #require(session.saveAndCloseTab(close) { attempt, url in
            try #require(attempt.documentID == tab.id && attempt.draft == draft && url == fixture.file)
            #expect(try await store.drafts() == [draft])
            let receipt = try OriginalFileWriter.save(attempt, at: url, afterReplacement: {}, syncAfterReplacement: { fd in
                syncAttempts.append(fd)
                throw OriginalFileWriter.SaveError.accessDenied
            })
            if case .unverifiedAfterReplacement(let directory) = receipt.outcome { retainedDirectory = directory }
            return receipt
        })
        await save.value

        #expect(syncAttempts.count == 2, "Both pinned directories must be attempted despite the first denial.")
        #expect(Set(syncAttempts).count == 2)
        let directory = try #require(retainedDirectory)
        #expect(directory.deletingLastPathComponent().path == fixture.directory.path)
        let displacedFiles = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        try #require(displacedFiles.count == 1)
        let displaced = try #require(displacedFiles.first)
        #expect(try Data(contentsOf: fixture.file) == publishedBytes)
        #expect(try Data(contentsOf: displaced) == fixture.originalBytes)
        let warning = try #require(session.selectedOriginalSaveWarning)
        #expect(warning.message.contains("置き換え後の原本を確認できない"))
        #expect(warning.message.contains("原本保存を停止"))
        #expect(warning.message.contains("「コピーを保存…」"))
        #expect(warning.message.contains("原本と同じフォルダの「\(directory.lastPathComponent)」に置き換え前のファイルが残っている場合があります"))
        #expect(session.selectedOriginalSaveConflict == nil)
        #expect(session.fileNotice?.contains("原本に保存しました") != true)
        #expect(session.pendingDiscard == nil && session.isBusy == false)
        #expect(session.tabs.selectedID == tab.id && session.tabs.selectedTab?.isDirty == true)
        #expect(session.exitSaveTargets == nil)
        var exitReply: Bool?
        let exitSave = session.saveDraftsBeforeExit(exitTargets) { exitReply = $0 }
        #expect(exitSave == nil && exitReply == false)

        let newGrant = AccessLifetime()
        try await reselect(fixture.file, in: session, tracking: newGrant)
        #expect(originalGrant.access != nil && newGrant.access == nil)
        #expect(session.tabs.tabs.map(\.id) == tabIDs && session.tabs.selectedID == tab.id)
        #expect(session.fileNotice?.contains("原本を選び直しました") != true)
        #expect(session.selectedOriginalSaveWarning == warning)
        #expect(session.canSaveDocument == false && session.canSaveOriginal == false && session.canSaveAs == false)
        session.requestDocumentSave()
        #expect(session.requestOriginalSave(write: unexpectedWriter) == nil)
        #expect(session.requestSaveAs() == nil)
        #expect(session.isSavingOriginal == false && session.firstSaveRequest == nil && session.saveCopyRequest == nil)
        #expect(syncAttempts.count == 2)

        // The warning can rescue only its own selected draft, and only by making a copy.
        #expect(session.canRequestUnverifiedOriginalSaveCopy)
        session.requestUnverifiedOriginalSaveCopy(UUID())
        #expect(session.saveCopyRequest == nil)
        session.selectTab(otherID)
        try #require(session.tabs.selectedID == otherID)
        #expect(session.canRequestUnverifiedOriginalSaveCopy == false)
        session.requestUnverifiedOriginalSaveCopy(warning.id)
        #expect(session.saveCopyRequest == nil)
        session.selectTab(tab.id)
        try #require(session.tabs.selectedID == tab.id)
        session.tabs.setComposing(true, in: tab.id)
        #expect(session.canRequestUnverifiedOriginalSaveCopy == false)
        session.requestUnverifiedOriginalSaveCopy(warning.id)
        #expect(session.saveCopyRequest == nil)
        session.tabs.setComposing(false, in: tab.id)
        try #require(session.canRequestUnverifiedOriginalSaveCopy)
        session.requestUnverifiedOriginalSaveCopy(warning.id)
        let copy = try #require(session.saveCopyRequest)
        #expect(copy.documentID == tab.id && copy.source.utf8.elementsEqual(edited.utf8))
        #expect(session.firstSaveRequest == nil && session.isSavingOriginal == false)
        let copyURL = fixture.directory.appending(path: "rescue.md")
        await session.writeRequestedCopy(copy.id, to: copyURL)
        #expect(try Data(contentsOf: copyURL) == publishedBytes)
        #expect(try Data(contentsOf: fixture.file) == publishedBytes)
        #expect(try Data(contentsOf: displaced) == fixture.originalBytes)
        #expect(session.selectedOriginalSaveWarning == warning && session.canSaveDocument == false)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == fixture.originalBytes)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(edited.utf8) == true)
        #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
        #expect(try await store.drafts() == [draft])
    }

    @Test(arguments: [false, true])
    func withoutRecoveryReadOnlyOpenRemainsAvailable(recoveryUnavailable: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.writeOriginal()
        let store = DraftRecoveryStore(directory: fixture.recoveryDirectory)
        let queue = recoveryUnavailable ? RecoveryCheckpointQueue(store: store) : nil
        let session = WorkspaceSession(source: "合成原稿", recovery: queue, recoveryUnavailable: recoveryUnavailable)
        session.requestOpenForEditing()
        #expect(session.openRequest == nil)
        session.requestOpen()
        let request = try #require(session.openRequest)
        await session.openSelectedFile(request) { _ in try await SelectedTextFile.read(from: fixture.file) }
        let tab = try #require(session.tabs.selectedTab)
        #expect(tab.isReadOnly)
        session.applyCommittedSource("変更しない", to: tab.id)
        #expect(session.tabs.selectedTab?.document.source == tab.document.source)
        #expect(session.tabs.recoveryDraft(for: tab.id) == nil)
        #expect(session.canSaveOriginal == false)
        #expect(session.requestOriginalSave() == nil)
        #expect(try Data(contentsOf: fixture.file) == fixture.originalBytes)
    }

    private func openForEditing(_ url: URL, in session: WorkspaceSession,
                                legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil) async throws -> UUID {
        let previous = session.tabs.selectedID
        session.requestOpenForEditing(legacyEncoding: legacyEncoding)
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { encoding in
            #expect(encoding == legacyEncoding)
            return SelectedOpenAccess(url: url)
        })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.id != previous && tab.originalSaveBaseline != nil && tab.isReadOnly == false)
        return tab.id
    }

    private func expectOtherOperationsBlocked(in session: WorkspaceSession, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(session.isSavingOriginal && session.isBusy, sourceLocation: sourceLocation)
        #expect(session.canSaveOriginal == false, sourceLocation: sourceLocation)
        #expect(session.canSaveCopy == false, sourceLocation: sourceLocation)
        #expect(session.canExport == false, sourceLocation: sourceLocation)
        let competingSave = session.requestOriginalSave(write: unexpectedWriter)
        #expect(competingSave == nil, sourceLocation: sourceLocation)
        session.requestSaveCopy()
        session.requestExport(.html)
        session.requestOpenForEditing()
        #expect(session.saveCopyRequest == nil, sourceLocation: sourceLocation)
        #expect(session.exportRequest == nil, sourceLocation: sourceLocation)
        #expect(session.openRequest == nil, sourceLocation: sourceLocation)
        #expect(session.reserveExitDiscard() == nil, sourceLocation: sourceLocation)
    }

    private func unexpectedWriter(_ attempt: ScratchTabs.OriginalSaveAttempt, _ url: URL) async throws -> OriginalFileWriter.Receipt {
        Issue.record("The original writer must not be entered without a current, exactly checkpointed draft.")
        throw OriginalFileWriter.SaveError.accessDenied
    }

    private struct Fixture {
        let directory: URL
        let bom = Data([0xEF, 0xBB, 0xBF])
        var originalBytes: Data { bom + Data("原本\r\n次の行\n".utf8) }
        var file: URL { directory.appending(path: "original.md") }
        var recoveryDirectory: URL { directory.appending(path: "recovery", directoryHint: .isDirectory) }

        init() throws {
            let resolved = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
            let path = try #require(resolved)
            defer { free(path) }
            directory = URL(filePath: String(cString: path), directoryHint: .isDirectory)
                .appending(path: "hazakura-original-save-\(UUID())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func writeOriginal() throws { try originalBytes.write(to: file, options: .withoutOverwriting) }

        func remove() {
            let resolved = directory.resolvingSymlinksInPath()
            if resolved.path == directory.path { try? FileManager.default.removeItem(at: resolved) }
        }
    }
}
