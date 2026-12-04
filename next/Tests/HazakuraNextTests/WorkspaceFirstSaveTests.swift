import AppKit
import Darwin
import Foundation
import Testing
@testable import HazakuraNext
@testable import HazakuraNextCore

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceFirstSaveTests {
    @Test(arguments: [false, true])
    func firstSaveKeepsTheTabAndTheNextOriginalSaveSurvivesReopening(leadingBOMScalar: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        session.newTab()
        let untitled = try #require(session.tabs.selectedTab)
        #expect(untitled.originalSaveBaseline == nil)
        #expect(session.canSaveOriginal == false)

        let source = (leadingBOMScalar ? "\u{FEFF}" : "") + "# か\u{3099}\r\n本文\n末尾\r"
        let bom = Data(leadingBOMScalar ? [0xEF, 0xBB, 0xBF] : [])
        let initialBytes = bom + Data(source.utf8)
        session.applyCommittedSource(source, to: untitled.id)
        let dirtyTab = try #require(session.tabs.selectedTab)
        let untitledName = session.tabDisplayTitle(for: dirtyTab, in: .english)
        #expect(WorkspaceSession.tabAccessibilityLabel(for: dirtyTab, title: untitledName, in: .english) == untitledName + ", Unsaved changes")
        let draft = try #require(session.tabs.recoveryDraft(for: untitled.id))
        let otherDraft = RecoveryDraft(id: UUID(), revision: 1, source: "別の合成原稿\n")
        try await fixture.store.checkpoint(otherDraft)
        let tabIDs = session.tabs.tabs.map(\.id)

        #expect(session.canSaveDocument)
        let request = try #require(session.requestFirstSave())
        await session.writeRequestedFirstSave(request, to: fixture.access)

        #expect(try Data(contentsOf: fixture.file) == initialBytes)
        #expect(session.tabs.tabs.map(\.id) == tabIDs)
        #expect(session.tabs.selectedID == untitled.id)
        #expect(session.tabs.selectedTab?.document.revision == draft.revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        let firstBaseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        #expect(firstBaseline.name == fixture.file.lastPathComponent)
        #expect(firstBaseline.originalBytes == initialBytes)
        let savedTab = try #require(session.tabs.selectedTab)
        let savedName = session.tabDisplayTitle(for: savedTab, in: .english)
        #expect(WorkspaceSession.tabAccessibilityLabel(for: savedTab, title: savedName, in: .english) == firstBaseline.name)
        #expect(session.tabs.recoveryDraft(for: untitled.id) == nil)
        #expect(try await fixture.store.drafts() == [otherDraft])
        #expect(session.canSaveOriginal == false)
        #expect(session.requestFirstSave() == nil)

        let appended = source + "追記🌸\n"
        let finalBytes = bom + Data(appended.utf8)
        session.applyCommittedSource(appended, to: untitled.id)
        #expect(session.canSaveDocument)
        let secondSave = try #require(session.requestOriginalSave())
        await secondSave.value

        #expect(try Data(contentsOf: fixture.file) == finalBytes)
        #expect(session.tabs.selectedID == untitled.id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == finalBytes)
        #expect(session.tabs.recoveryDraft(for: untitled.id) == nil)
        #expect(try await fixture.store.drafts() == [otherDraft])
        let discardRequest = session.prepareTabClose()
        #expect(discardRequest == nil, "A saved tab must not need discard confirmation.")
        try #require(session.tabs.tabs.contains { $0.id == untitled.id } == false)

        session.requestOpenForEditing()
        let reopen = try #require(session.openRequest)
        await session.openSelectedFileForEditing(reopen, choose: { _ in fixture.access })
        let reopened = try #require(session.tabs.selectedTab)
        #expect(reopened.id != untitled.id)
        #expect(reopened.isReadOnly == false)
        #expect(reopened.originalSaveBaseline?.originalBytes == finalBytes)
        #expect(reopened.document.source.utf8.elementsEqual(appended.utf8))
        #expect(session.tabs.recoveryDraft(for: reopened.id) == nil)
    }

    enum FullRecoverySaveCase: CaseIterable { case unchanged, normalizedEdit, changedStoredBytes }

    @Test(arguments: FullRecoverySaveCase.allCases)
    func firstSaveFromFullRecoveryStoreRequiresTheRestoredBytesToBeUnchanged(_ scenario: FullRecoverySaveCase) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let source = "# か\u{3099}🌸\r\n本文\n末尾\r"
        let editedSource = "# が🌸\r\n本文\n末尾\r"
        let expectedBytes = Data(source.utf8)
        // A canonically equivalent edit still changes the UTF-8 bytes that would need protection.
        try #require(editedSource == source && Data(editedSource.utf8) != expectedBytes)
        let chosen = RecoveryDraft(id: UUID(), revision: 17, source: source)
        let stored = (1...32).map { number in
            number == 17 ? chosen : RecoveryDraft(id: UUID(), revision: UInt64(number), source: "別の合成原稿 \(number)\n")
        }
        for draft in stored { try await fixture.store.checkpoint(draft) }
        let overflow = RecoveryDraft(id: UUID(), revision: 1, source: "上限照合\n")
        await #expect(throws: DraftRecoveryStore.StoreError.capacityExceeded) {
            try await fixture.store.checkpoint(overflow)
        }

        session.requestRecovery()
        let candidates = try await session.recoveryCandidates()
        try #require(candidates == stored)
        let candidate = try #require(candidates.first { $0.id == chosen.id })
        try #require(session.restore(candidate) == .restored)
        session.showsRecovery = false // Model the recovery sheet closing before ⌘S.
        let restored = try #require(session.tabs.selectedTab)
        let copy = try #require(session.tabs.recoveryDraft(for: restored.id))
        try #require(copy.id != candidate.id && Data(copy.source.utf8) == expectedBytes)
        try #require(restored.originalSaveBaseline == nil)
        let tabIDs = session.tabs.tabs.map(\.id)
        let liveSource = scenario == .normalizedEdit ? editedSource : source
        if scenario == .normalizedEdit { session.applyCommittedSource(liveSource, to: restored.id) }
        let live = try #require(session.tabs.recoveryDraft(for: restored.id))
        try #require(Data(live.source.utf8) == Data(liveSource.utf8))
        if scenario == .normalizedEdit { try #require(live.revision > copy.revision) }
        await fixture.queue.waitForCurrentWorker()
        var expectedRecords = stored
        if scenario == .changedStoredBytes {
            // Simulate a stale recovery listing: same stored ID/revision, other UTF-8 bytes.
            let changed = RecoveryDraft(id: chosen.id, revision: chosen.revision, source: editedSource)
            try #require(try await fixture.store.discard(chosen))
            try await fixture.store.checkpoint(changed)
            expectedRecords = stored.filter { $0.id != chosen.id } + [changed]
        }
        try #require(FileManager.default.fileExists(atPath: fixture.file.path) == false)

        session.requestDocumentSave()
        let request = try #require(session.firstSaveRequest)
        var writerWasCalled = false
        await session.writeRequestedFirstSave(request.id, to: fixture.access) { attempt, url in
            writerWasCalled = true
            return try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
        }
        await fixture.queue.waitForCurrentWorker()

        #expect(try await fixture.store.drafts() == expectedRecords, "Saving must not change any of the 32 stored records.")
        #expect(session.tabs.tabs.map(\.id) == tabIDs)
        #expect(session.firstSaveRequest == nil && session.isBusy == false)
        let tab = try #require(session.tabs.selectedTab)
        #expect(tab.id == restored.id)
        #expect(tab.document.revision == live.revision)
        #expect(Data(tab.document.source.utf8) == Data(liveSource.utf8))

        if scenario != .unchanged {
            #expect(writerWasCalled == false, "Without an exact recovery snapshot, publication must not start.")
            #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
            #expect(tab.originalSaveBaseline == nil && tab.isDirty)
            #expect(session.tabs.recoveryDraft(for: tab.id) == live)
            #expect(session.selectedRecoveryStatus == .unconfirmed)
            let target = try #require(session.recoveryCopyTarget)
            session.applyCommittedSource("救出後の別の版", to: tab.id)
            session.requestRecoveryCopy(target)
            #expect(session.saveCopyRequest == nil, "A stale rescue button must not export a different revision.")
        } else {
            try #require(FileManager.default.fileExists(atPath: fixture.file.path),
                         "An untouched restore should save at capacity when its exact recovery record still exists.")
            let reopened = try await SelectedTextFile.read(from: fixture.file)
            #expect(reopened.originalBytes == expectedBytes)
            let baseline = try #require(tab.originalSaveBaseline)
            #expect(baseline.name == fixture.file.lastPathComponent)
            #expect(baseline.originalBytes == expectedBytes && baseline.version == reopened.version)
            #expect(tab.isDirty == false && session.tabs.recoveryDraft(for: tab.id) == nil)
            #expect(fixture.queue.failure == nil && !fixture.queue.canRetryFailedCheckpoints)
            #expect(session.canSaveAs, "The verified first save must retain access to the chosen file.")
        }
    }

    @Test func corruptRecoveryManifestAllowsAnIndependentCopyWithoutClosingOrRebinding() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        try await fixture.store.checkpoint(RecoveryDraft(id: UUID(), revision: 1, source: "既存の復旧原稿"))
        let manifest = fixture.directory.appending(path: "recovery/drafts.manifest")
        let damaged = Data("broken manifest".utf8)
        try damaged.write(to: manifest)
        let tab = try #require(session.tabs.selectedTab)
        let source = "未保存の本文。\r\n"
        session.applyCommittedSource(source, to: tab.id)
        let save = try #require(session.requestFirstSave(followUp: .closeTab))
        await session.writeRequestedFirstSave(save, to: fixture.access, using: unexpectedWriter)
        let target = try #require(session.recoveryCopyTarget)
        session.requestRecoveryCopy(target)
        let request = try #require(session.saveCopyRequest)
        await session.writeRequestedCopy(request.id, to: fixture.original)
        #expect(try Data(contentsOf: fixture.original) == Data(source.utf8))
        #expect(try Data(contentsOf: manifest) == damaged)
        #expect(!FileManager.default.fileExists(atPath: fixture.file.path))
        #expect(session.tabs.selectedID == tab.id && session.tabs.selectedTab?.isDirty == true)
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
    }

    @Test func saveCommandUsesTheKnownEncodingOfAnEditableCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let original = fixture.directory.appending(path: "source.txt")
        let source = "日本語\r\n"
        let bytes = Data([0xFF, 0xFE]) + (try #require(source.data(using: .utf16LittleEndian)))
        try bytes.write(to: original, options: .withoutOverwriting)
        let baseline = try await SelectedTextFile.read(from: original)
        let readOnlyID = session.tabs.openReadOnly(baseline)
        try #require(readOnlyID != nil)
        session.makeEditableCopy()
        let copyID = try #require(session.tabs.selectedID)
        #expect(copyID != readOnlyID)

        session.requestDocumentSave()
        let request = try #require(session.firstSaveRequest)
        #expect(request.attempt.encoding == .utf16LE)
        await session.writeRequestedFirstSave(request.id, to: fixture.access)
        #expect(session.tabs.selectedID == copyID)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.format.encoding == .utf16LE)
        #expect(try Data(contentsOf: fixture.file) == bytes)
        #expect(try Data(contentsOf: original) == bytes)
    }

    @Test func receiptForADifferentDestinationDoesNotAssociateOrClearRecovery() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("宛先照合の合成原稿\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let request = try #require(session.requestFirstSave())
        let other = fixture.directory.appending(path: "different.txt")
        await session.writeRequestedFirstSave(request, to: fixture.access) { attempt, _ in
            try await SelectedTextCopyWriter.writeFirstSave(attempt, to: other)
        }
        #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        #expect(try Data(contentsOf: other) == Data(draft.source.utf8))
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
    }

    @Test func cancelledSelectionCannotWriteOrCancelAFreshRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("取消後も残す原稿\r\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        await fixture.queue.waitForCurrentWorker()
        let cancelled = try #require(session.requestFirstSave())
        session.cancelFirstSave(cancelled)

        #expect(session.isBusy == false)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        let retry = try #require(session.requestFirstSave())
        #expect(retry != cancelled)
        await session.writeRequestedFirstSave(cancelled, to: fixture.access, using: unexpectedWriter)
        session.cancelFirstSave(cancelled)
        #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        #expect(session.tabs.recoveryDraft(for: id) == draft)

        await session.writeRequestedFirstSave(retry, to: fixture.access)
        #expect(try Data(contentsOf: fixture.file) == Data(draft.source.utf8))
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline != nil)
    }

    @Test func existingDestinationLeavesTheFileAndRecoveryDraftUntouched() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let existing = Data("既存の合成原稿\r\n".utf8)
        try existing.write(to: fixture.file, options: .withoutOverwriting)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("まだ名前のない原稿\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        let request = try #require(session.requestFirstSave())
        await session.writeRequestedFirstSave(request, to: fixture.access)
        await fixture.queue.waitForCurrentWorker()

        #expect(try Data(contentsOf: fixture.file) == existing)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        #expect(session.canSaveOriginal == false)
        #expect(session.canSaveDocument)
        #expect(session.isBusy == false)
        #expect(session.fileNotice?.contains("同じ名前の項目が既にあります。別の名前を選んでください。") == true)
    }

    @Test func editingWhileTheWriterIsRunningSavesOnlyTheCapturedRevision() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let id = try #require(session.tabs.selectedID)
        let source = "先に確定した原稿\r\n"
        let laterSource = source + "書込み中の追記\n"
        // Bypass the ordinary edit enqueue: the explicit save must checkpoint this revision.
        let committed = session.tabs.applyCommittedSource(source, to: id)
        let captured = try #require(committed)
        let request = try #require(session.requestFirstSave())
        await session.writeRequestedFirstSave(request, to: fixture.access) { attempt, url in
            try #require(attempt.documentID == id && attempt.draft == captured)
            let protected = try await fixture.store.drafts()
            try #require(protected == [captured])
            #expect(session.isBusy)
            #expect(session.canRequestTabClose == false)
            #expect(session.requestFirstSave() == nil)
            session.applyCommittedSource(laterSource, to: id)
            return try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
        }
        await fixture.queue.waitForCurrentWorker()

        let later = try #require(session.tabs.recoveryDraft(for: id))
        #expect(later.id == captured.id && later.revision > captured.revision)
        #expect(later.source.utf8.elementsEqual(laterSource.utf8))
        #expect(try await fixture.store.drafts() == [later])
        #expect(try Data(contentsOf: fixture.file) == Data(source.utf8))
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(laterSource.utf8) == true)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == Data(source.utf8))
        #expect(session.canSaveOriginal)
    }

    @Test func verifiedFirstSaveClosesOnlyTheConfirmedUntitledTab() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let siblingID = try #require(session.tabs.selectedID)
        session.newTab()
        let id = try #require(session.tabs.selectedID)
        try #require(id != siblingID)
        let source = "# か\u{3099}\r\n本文\n末尾\r"
        let committed = session.tabs.applyCommittedSource(source, to: id)
        let draft = try #require(committed)
        let close = try #require(session.prepareTabClose())
        try #require(session.canSaveFromTabClose(close))

        let original = session.saveAndCloseTab(close)
        #expect(original == nil, "An untitled tab needs a destination before it can be saved.")
        await original?.value
        let request = try #require(session.firstSaveRequest)
        #expect(request.attempt.documentID == id && request.attempt.draft == draft)
        #expect(session.tabs.selectedID == id)
        #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        #expect(try await fixture.store.drafts().isEmpty)

        await session.writeRequestedFirstSave(request.id, to: fixture.access) { attempt, url in
            #expect(try await fixture.store.drafts() == [draft])
            let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
            #expect(session.tabs.selectedID == id, "Publication alone must not close the tab before receipt acceptance.")
            return receipt
        }

        #expect(try Data(contentsOf: fixture.file) == Data(source.utf8))
        #expect(session.tabs.tabs.map(\.id) == [siblingID])
        #expect(session.tabs.selectedID == siblingID)
        #expect(try await fixture.store.drafts().isEmpty)
        #expect(session.firstSaveRequest == nil && session.pendingDiscard == nil && session.isBusy == false)
    }

    @Test func firstSaveAndCloseKeepsTheUntitledDraftWhenParentSyncFails() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let id = try #require(session.tabs.selectedID)
        let source = "# か\u{3099}\r\n本文\n末尾\r"
        // Do not enqueue an edit checkpoint: this save must protect the captured draft itself.
        let committed = session.tabs.applyCommittedSource(source, to: id)
        let draft = try #require(committed)
        let close = try #require(session.prepareTabClose())
        let original = session.saveAndCloseTab(close)
        #expect(original == nil)
        await original?.value
        let request = try #require(session.firstSaveRequest)
        try #require(request.attempt.draft == draft)

        await session.writeRequestedFirstSave(request.id, to: fixture.access, using: writeWithUnconfirmedParentSync)

        #expect(try Data(contentsOf: fixture.file) == Data(source.utf8))
        let tab = try #require(session.tabs.selectedTab)
        #expect(tab.id == id)
        #expect(tab.originalSaveBaseline == nil && tab.isDirty)
        #expect(tab.document.revision == draft.revision)
        #expect(Data(tab.document.source.utf8) == Data(source.utf8))
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        #expect(session.firstSaveRequest == nil && session.pendingDiscard == nil && session.isBusy == false)
        #expect(session.fileNotice?.contains("選んだ場所にファイルが残っている場合があります") == true)
    }

    @Test func firstSaveAndCloseDoesNotCloseOverNewerCommittedInput() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let id = try #require(session.tabs.selectedID)
        let source = "確定した本文\r\n"
        let later = source + "書込み中の追記\n"
        let committed = session.tabs.applyCommittedSource(source, to: id)
        let captured = try #require(committed)
        let close = try #require(session.prepareTabClose())
        let original = session.saveAndCloseTab(close)
        #expect(original == nil)
        await original?.value
        let request = try #require(session.firstSaveRequest)

        await session.writeRequestedFirstSave(request.id, to: fixture.access) { attempt, url in
            try #require(attempt.draft == captured)
            let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
            session.applyCommittedSource(later, to: id)
            return receipt
        }
        await fixture.queue.waitForCurrentWorker()

        let live = try #require(session.tabs.recoveryDraft(for: id))
        #expect(live.revision > captured.revision)
        #expect(live.source.utf8.elementsEqual(later.utf8))
        #expect(try await fixture.store.drafts() == [live])
        let savedBytes = Data(source.utf8)
        #expect(try Data(contentsOf: fixture.file) == savedBytes)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == savedBytes)
        #expect(session.canSaveOriginal)
    }

    @Test(arguments: [false, true])
    func firstSaveAndCloseKeepsTheDraftWhenDestinationIsCancelledOrExists(existingDestination: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("まだ名前のない原稿\r\n", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        await fixture.queue.waitForCurrentWorker()
        let close = try #require(session.prepareTabClose())
        let original = session.saveAndCloseTab(close)
        #expect(original == nil)
        await original?.value
        let request = try #require(session.firstSaveRequest)

        if existingDestination {
            let bytes = Data("既存の合成原稿\n".utf8)
            try bytes.write(to: fixture.file, options: .withoutOverwriting)
            await session.writeRequestedFirstSave(request.id, to: fixture.access)
            #expect(try Data(contentsOf: fixture.file) == bytes)
            #expect(session.fileNotice != nil)
        } else {
            session.cancelFirstSave(request.id)
            await session.writeRequestedFirstSave(request.id, to: fixture.access, using: unexpectedWriter)
            #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        }

        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        #expect(session.firstSaveRequest == nil && session.pendingDiscard == nil && session.isBusy == false)
        let retry = try #require(session.prepareTabClose())
        #expect(retry != close && session.canSaveFromTabClose(retry))
    }

    @Test func nativeCompositionThatStartsDuringCheckpointPreventsPublication() async throws {
        let window = hiddenWindow()
        defer { window.close() }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = editor
        try #require(window.makeFirstResponder(editor))
        let fixture = try Fixture(afterCheckpoint: {
            // Deliberately no composition callback to the model.
            editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
        })
        defer { fixture.remove() }
        let session = fixture.session
        session.window = window
        let id = try #require(session.tabs.selectedID)
        let committed = session.tabs.applyCommittedSource("確定した合成原稿\n", to: id)
        let draft = try #require(committed)
        let request = try #require(session.requestFirstSave())
        await session.writeRequestedFirstSave(request, to: fixture.access, using: unexpectedWriter)

        #expect(editor.hasMarkedText() && session.tabs.isComposing == false)
        #expect(window.firstResponder === editor)
        #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
        #expect(session.canSaveDocument == false)
        #expect(session.requestFirstSave() == nil)
        #expect(session.isBusy == false)
    }

    @Test func reattachingTheSameWindowDoesNotAcceptAnEarlierSaveReceipt() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let window = hiddenWindow()
        defer { window.close() }
        session.window = window
        let id = try #require(session.tabs.selectedID)
        let committed = session.tabs.applyCommittedSource("既に公開された合成原稿\n", to: id)
        let draft = try #require(committed)
        let request = try #require(session.requestFirstSave())
        await session.writeRequestedFirstSave(request, to: fixture.access) { attempt, url in
            let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
            try #require(receipt.attemptID == attempt.id)
            guard case .saved = receipt.outcome else {
                Issue.record("Expected a verified publication before detaching the window.")
                return receipt
            }
            try #require(session.window === window)
            // Identity alone cannot detect an intervening detachment.
            session.window = nil
            session.window = window
            return receipt
        }

        #expect(session.window === window)
        #expect(try Data(contentsOf: fixture.file) == Data(draft.source.utf8))
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline == nil)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        #expect(session.isBusy == false)
    }

    @Test(arguments: [SelectedTextFile.Encoding.utf8, .utf8BOM, .utf16LE, .utf16BE])
    func saveAsKeepsTheEditorIdentityAndNextOriginalSaveOnlyUpdatesTheNewFile(
        _ originalEncoding: SelectedTextFile.Encoding
    ) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let original = "# 原本\r\n二行目\n末尾\r"
        let originalBytes = try encodedBytes(original, as: originalEncoding)
        let opened = try await openOriginal(originalBytes, in: fixture)
        let tabIDs = session.tabs.tabs.map(\.id)
        let editorIDs = session.editorTabs.map(\.id)
        let source = "\u{FEFF}# か\u{3099}🌸\r\n本文\n末尾\r"
        let savedEncoding: SelectedTextFile.Encoding = originalEncoding == .utf8 ? .utf8BOM : originalEncoding
        let expected = try encodedBytes(source, as: savedEncoding)
        session.applyCommittedSource(source, to: opened.id)
        let captured = try #require(session.tabs.recoveryDraft(for: opened.id))
        let otherDraft = RecoveryDraft(id: UUID(), revision: 1, source: "別の合成原稿\n")
        try await fixture.store.checkpoint(otherDraft)

        try #require(session.canSaveAs)
        let request = try #require(session.requestSaveAs())
        let current = try #require(session.prepareFirstSaveDestination(request))
        #expect(current.attempt.encoding == savedEncoding)
        #expect(session.saveCopyRequest == nil)
        await session.writeRequestedFirstSave(request, to: fixture.access)

        #expect(try Data(contentsOf: fixture.original) == originalBytes)
        #expect(try Data(contentsOf: fixture.file) == expected)
        #expect(session.tabs.tabs.map(\.id) == tabIDs)
        #expect(session.editorTabs.map(\.id) == editorIDs, "Same ID keeps the native editor in the view deck.")
        let saved = try #require(session.tabs.selectedTab)
        #expect(saved.id == opened.id)
        #expect(saved.document.revision == captured.revision)
        #expect(saved.document.source.utf8.elementsEqual(source.utf8))
        #expect(saved.originalSaveBaseline?.name == fixture.file.lastPathComponent)
        #expect(saved.originalSaveBaseline?.format.encoding == savedEncoding)
        #expect(saved.originalSaveBaseline?.originalBytes == expected)
        #expect(session.tabs.recoveryDraft(for: opened.id) == nil)
        #expect(try await fixture.store.drafts() == [otherDraft])
        #expect(session.canSaveOriginal == false)

        let appended = source + "追記\n"
        session.applyCommittedSource(appended, to: opened.id)
        let followUp = try #require(session.requestOriginalSave())
        await followUp.value
        let finalBytes = try encodedBytes(appended, as: savedEncoding)
        #expect(try Data(contentsOf: fixture.file) == finalBytes)
        #expect(try Data(contentsOf: fixture.original) == originalBytes)
        let reopened = try await SelectedTextFile.read(from: fixture.file)
        #expect(reopened.source.utf8.elementsEqual(appended.utf8))
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == reopened.version)
        #expect(session.tabs.recoveryDraft(for: opened.id) == nil)
        #expect(try await fixture.store.drafts() == [otherDraft])
    }

    @Test func copySaveDoesNotRetargetWhileCleanSaveAsDoes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let originalBytes = Data("原本\r\n".utf8)
        let opened = try await openOriginal(originalBytes, in: fixture)
        let prior = try #require(opened.originalSaveBaseline)
        let copy = fixture.directory.appending(path: "copy.txt")
        #expect(session.canSaveOriginal == false)

        session.requestSaveCopy()
        let copyRequest = try #require(session.saveCopyRequest)
        #expect(session.firstSaveRequest == nil)
        #expect(session.canSaveAs == false)
        #expect(session.requestSaveAs() == nil)
        await session.writeRequestedCopy(copyRequest.id, to: copy)
        #expect(try Data(contentsOf: copy) == originalBytes)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == prior.version)

        try #require(session.canSaveAs, "A clean tab can explicitly continue editing at a new name.")
        let request = try #require(session.requestSaveAs())
        #expect(session.firstSaveRequest?.attempt.draft == nil)
        await session.writeRequestedFirstSave(request, to: fixture.access)
        #expect(session.tabs.selectedID == opened.id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.name == fixture.file.lastPathComponent)
        #expect(try Data(contentsOf: fixture.file) == originalBytes)
        #expect(try Data(contentsOf: fixture.original) == originalBytes)
        #expect(try await fixture.store.drafts().isEmpty)
    }

    enum SaveAsRejection: CaseIterable, Sendable {
        case cancelled, originalPath, existingFile, permissionDenied, unverifiedPublication, unconfirmedParentSync
        case differentReceiptDestination
    }

    @Test(arguments: SaveAsRejection.allCases)
    func saveAsFailureKeepsTheOriginalAuthorizationAndRecovery(_ rejection: SaveAsRejection) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let originalBytes = Data("原本\r\n".utf8)
        let opened = try await openOriginal(originalBytes, in: fixture)
        let prior = try #require(opened.originalSaveBaseline)
        let source = "上書きしてはいけない合成原稿\n"
        let editedBytes = Data(source.utf8)
        session.applyCommittedSource(source, to: opened.id)
        let draft = try #require(session.tabs.recoveryDraft(for: opened.id))
        await fixture.queue.waitForCurrentWorker()
        let request = try #require(session.requestSaveAs())
        var expectedDestinationBytes: Data?
        switch rejection {
        case .cancelled:
            session.cancelFirstSave(request)
            let retry = try #require(session.requestSaveAs())
            #expect(retry != request)
            await session.writeRequestedFirstSave(request, to: fixture.access, using: unexpectedWriter)
            session.cancelFirstSave(request)
            #expect(session.prepareFirstSaveDestination(retry)?.id == retry)
            session.cancelFirstSave(retry)
        case .originalPath:
            let originalAccess = SelectedOpenAccess(url: fixture.original, needsStop: false)
            await session.writeRequestedFirstSave(request, to: originalAccess)
        case .existingFile:
            let existing = Data("既存の別ファイル\r\n".utf8)
            try existing.write(to: fixture.file, options: .withoutOverwriting)
            expectedDestinationBytes = existing
            await session.writeRequestedFirstSave(request, to: fixture.access)
        case .permissionDenied:
            await session.writeRequestedFirstSave(request, to: fixture.access) { _, _ in
                throw SelectedTextCopyWriter.WriteError.accessDenied
            }
        case .unverifiedPublication:
            expectedDestinationBytes = editedBytes
            await session.writeRequestedFirstSave(request, to: fixture.access) { attempt, url in
                try SelectedTextCopyWriter.writeFirstSave(attempt, to: url, afterPublication: {
                    throw SelectedTextCopyWriter.WriteError.accessDenied
                })
            }
        case .unconfirmedParentSync:
            expectedDestinationBytes = editedBytes
            await session.writeRequestedFirstSave(request, to: fixture.access, using: writeWithUnconfirmedParentSync)
            #expect(session.fileNotice?.contains("選んだ場所にファイルが残っている場合があります") == true)
        case .differentReceiptDestination:
            let different = fixture.directory.appending(path: "different.txt")
            await session.writeRequestedFirstSave(request, to: fixture.access) { attempt, _ in
                try await SelectedTextCopyWriter.writeFirstSave(attempt, to: different)
            }
            #expect(try Data(contentsOf: different) == editedBytes)
        }

        #expect(try Data(contentsOf: fixture.original) == originalBytes)
        if let expectedDestinationBytes {
            #expect(try Data(contentsOf: fixture.file) == expectedDestinationBytes)
        } else {
            #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        }
        let tab = try #require(session.tabs.selectedTab)
        #expect(tab.id == opened.id && tab.isDirty)
        #expect(tab.originalSaveBaseline?.version == prior.version)
        #expect(tab.document.revision == draft.revision)
        #expect(Data(tab.document.source.utf8) == editedBytes)
        #expect(session.tabs.recoveryDraft(for: opened.id) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        #expect(session.firstSaveRequest == nil && session.isBusy == false)

        // The old baseline alone does not prove the old access was retained.
        let next = try #require(session.requestOriginalSave())
        await next.value
        #expect(try Data(contentsOf: fixture.original) == editedBytes)
        if let expectedDestinationBytes {
            #expect(try Data(contentsOf: fixture.file) == expectedDestinationBytes)
        } else {
            #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        }
    }

    @Test func saveAsKeepsNewerInputAndItsRecoveryOnTheReboundTab() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let originalBytes = Data("元の本文\r\n".utf8)
        let opened = try await openOriginal(originalBytes, in: fixture)
        let source = "公開される合成原稿\r\n"
        let laterSource = source + "書込み中の追記\n"
        // Bypass the edit enqueue so the save itself must protect its captured revision.
        let committed = session.tabs.applyCommittedSource(source, to: opened.id)
        let captured = try #require(committed)
        let request = try #require(session.requestSaveAs())
        await session.writeRequestedFirstSave(request, to: fixture.access) { attempt, url in
            try #require(attempt.draft == captured)
            try #require(try await fixture.store.drafts() == [captured])
            #expect(session.canSaveAs == false)
            #expect(session.requestSaveAs() == nil)
            session.applyCommittedSource(laterSource, to: opened.id)
            return try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
        }
        await fixture.queue.waitForCurrentWorker()

        let later = try #require(session.tabs.recoveryDraft(for: opened.id))
        #expect(later.id == captured.id && later.revision > captured.revision)
        #expect(later.source.utf8.elementsEqual(laterSource.utf8))
        #expect(try await fixture.store.drafts() == [later])
        #expect(session.tabs.selectedID == opened.id)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(laterSource.utf8) == true)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == Data(source.utf8))
        #expect(try Data(contentsOf: fixture.file) == Data(source.utf8))
        #expect(try Data(contentsOf: fixture.original) == originalBytes)
        #expect(session.canSaveOriginal)
    }

    @Test func saveAsRejectsAReceiptAfterTheOriginalSaveBaselineChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let originalBytes = Data("元の本文\n".utf8)
        let opened = try await openOriginal(originalBytes, in: fixture)
        let prior = try #require(opened.originalSaveBaseline)
        let source = "両方の書込みで使う同じ本文\r\n"
        let expected = Data(source.utf8)
        session.applyCommittedSource(source, to: opened.id)
        let draft = try #require(session.tabs.recoveryDraft(for: opened.id))
        let request = try #require(session.requestSaveAs())
        await session.writeRequestedFirstSave(request, to: fixture.access) { attempt, url in
            let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
            guard case .saved = receipt.outcome else {
                Issue.record("The Save As receipt must be verified before testing its stale baseline.")
                return receipt
            }

            // The session normally serializes saves. Advance the baseline directly at the
            // core boundary to isolate receipt revalidation from the busy and revision gates.
            let other = try #require(session.tabs.prepareOriginalSave(for: opened.id))
            let otherReceipt = try await OriginalFileWriter.save(other, at: fixture.original)
            let recorded = session.tabs.recordOriginalSave(other, receipt: otherReceipt)
            try #require(recorded)
            try #require(session.tabs.selectedTab?.originalSaveBaseline?.version != prior.version)
            #expect(session.tabs.selectedTab?.document.revision == attempt.revision)
            return receipt
        }

        #expect(try Data(contentsOf: fixture.file) == expected)
        let currentOriginal = try await SelectedTextFile.read(from: fixture.original)
        #expect(currentOriginal.originalBytes == expected)
        #expect(session.tabs.selectedID == opened.id)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == currentOriginal.version)
        #expect(try await fixture.store.drafts() == [draft], "A stale Save As must not clear the captured checkpoint.")
        #expect(session.firstSaveRequest == nil && session.isBusy == false)
    }

    @Test func saveAsRejectsAnOlderRevisionBeforePublication() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let originalBytes = Data("元の本文\n".utf8)
        let opened = try await openOriginal(originalBytes, in: fixture)
        let prior = try #require(opened.originalSaveBaseline)
        session.applyCommittedSource("パネルを開いた時点の原稿\n", to: opened.id)
        let request = try #require(session.requestSaveAs())
        try #require(session.prepareFirstSaveDestination(request) != nil)
        session.applyCommittedSource("確定後の新しい原稿\n", to: opened.id)
        let later = try #require(session.tabs.recoveryDraft(for: opened.id))

        #expect(session.prepareFirstSaveDestination(request) == nil)
        await session.writeRequestedFirstSave(request, to: fixture.access, using: unexpectedWriter)
        await fixture.queue.waitForCurrentWorker()
        #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        #expect(try Data(contentsOf: fixture.original) == originalBytes)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == prior.version)
        #expect(session.tabs.recoveryDraft(for: opened.id) == later)
        #expect(try await fixture.store.drafts() == [later])
        #expect(session.firstSaveRequest == nil && session.isBusy == false)
    }

    @Test func saveAsRequiresAnEditableTabAndConfirmedNativeInput() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let window = hiddenWindow()
        defer { window.close() }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = editor
        session.window = window
        let source = "元の本文\n"
        let opened = try await openOriginal(Data(source.utf8), in: fixture)
        let original = try #require(opened.originalSaveBaseline)
        let readOnly = session.tabs.openReadOnly(original)
        try #require(readOnly != nil)
        #expect(session.canSaveAs == false)
        #expect(session.requestSaveAs() == nil)
        session.selectTab(opened.id)
        try #require(session.canSaveAs)
        try #require(window.makeFirstResponder(editor))
        editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText() && session.tabs.isComposing == false)
        #expect(session.canSaveAs == false)
        #expect(session.requestSaveAs() == nil)
        editor.unmarkText()
        try #require(session.canSaveAs)

        try #require(session.beginAssistCommit(documentID: opened.id, editor: editor, sourceBeforeEdit: source))
        session.finishAssistCommit(confirmed: false)
        #expect(session.hasUnconfirmedAssistEdit)
        #expect(session.canSaveAs == false)
        #expect(session.requestSaveAs() == nil)
    }

    @Test(arguments: [false, true])
    func newFileSaveCannotRecreateAnOpenEditableDestinationMovedOffDisk(saveAs: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let session = fixture.session
        let untitled = try #require(session.tabs.selectedID)
        let originalBytes = Data("保存元の合成原稿\n".utf8)
        let opened = try await openOriginal(originalBytes, in: fixture)
        let otherBytes = Data("別タブの合成原稿\n".utf8)
        try otherBytes.write(to: fixture.file, options: .withoutOverwriting)
        session.requestOpenForEditing()
        let open = try #require(session.openRequest)
        await session.openSelectedFileForEditing(open, choose: { _ in fixture.access })
        let other = try #require(session.tabs.selectedTab)
        let otherBaseline = try #require(other.originalSaveBaseline)
        try #require(other.id != opened.id && otherBaseline.originalBytes == otherBytes)

        let target = saveAs ? opened.id : untitled
        session.selectTab(target)
        let prior = session.tabs.selectedTab?.originalSaveBaseline?.version
        session.applyCommittedSource("未保存の本文\n", to: target)
        let draft = try #require(session.tabs.recoveryDraft(for: target))
        let moved = fixture.directory.appending(path: "moved.txt")
        try FileManager.default.moveItem(at: fixture.file, to: moved)
        try #require(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        let request = try #require(saveAs ? session.requestSaveAs() : session.requestFirstSave())
        await session.writeRequestedFirstSave(request, to: fixture.access)
        await fixture.queue.waitForCurrentWorker()

        #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        #expect(try Data(contentsOf: moved) == otherBytes)
        #expect(try Data(contentsOf: fixture.original) == originalBytes)
        #expect(session.tabs.selectedID == target)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == prior)
        #expect(session.tabs.tabs.first(where: { $0.id == other.id })?.originalSaveBaseline?.version == otherBaseline.version)
        #expect(session.tabs.recoveryDraft(for: target) == draft)
        #expect(try await fixture.store.drafts() == [draft])
        #expect(session.firstSaveRequest == nil && session.isBusy == false)
        let notice = try #require(session.fileNotice)
        #expect(notice.contains("開いているタブの保存先です。別の名前を選んでください。"))
        #expect(notice.contains("同じ名前の項目が既にあります。") == false)

        let retryDestination = fixture.directory.appending(path: "retry.md")
        let retryAccess = SelectedOpenAccess(url: retryDestination, needsStop: false)
        let retry = try #require(saveAs ? session.requestSaveAs() : session.requestFirstSave())
        await session.writeRequestedFirstSave(retry, to: retryAccess)
        await fixture.queue.waitForCurrentWorker()

        let savedBytes = Data(draft.source.utf8)
        #expect(try Data(contentsOf: retryDestination) == savedBytes)
        #expect(session.tabs.selectedID == target)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.name == retryDestination.lastPathComponent)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == savedBytes)
        #expect(session.tabs.recoveryDraft(for: target) == nil)
        #expect(try await fixture.store.drafts().isEmpty)
        #expect(session.firstSaveRequest == nil && session.isBusy == false)

        let retainedBaseline = session.tabs.tabs.first(where: { $0.id == other.id })?.originalSaveBaseline
        #expect(retainedBaseline?.name == fixture.file.lastPathComponent)
        #expect(retainedBaseline?.version == otherBaseline.version)
        #expect(FileManager.default.fileExists(atPath: fixture.file.path) == false)
        #expect(try Data(contentsOf: moved) == otherBytes)
        #expect(try Data(contentsOf: fixture.original) == originalBytes)
    }

    private func openOriginal(_ bytes: Data, in fixture: Fixture) async throws -> ScratchTabs.Tab {
        try bytes.write(to: fixture.original, options: .withoutOverwriting)
        let previous = fixture.session.tabs.selectedID
        fixture.session.requestOpenForEditing()
        let request = try #require(fixture.session.openRequest)
        await fixture.session.openSelectedFileForEditing(request, choose: { _ in
            SelectedOpenAccess(url: fixture.original, needsStop: false)
        })
        let tab = try #require(fixture.session.tabs.selectedTab)
        try #require(tab.id != previous && tab.originalSaveBaseline?.originalBytes == bytes)
        return tab
    }

    private func encodedBytes(_ source: String, as encoding: SelectedTextFile.Encoding) throws -> Data {
        switch encoding {
        case .utf8:
            return Data(source.utf8)
        case .utf8BOM:
            return Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8)
        case .utf16LE:
            return Data([0xFF, 0xFE]) + (try #require(source.data(using: .utf16LittleEndian)))
        case .utf16BE:
            return Data([0xFE, 0xFF]) + (try #require(source.data(using: .utf16BigEndian)))
        case .legacyJapanese:
            Issue.record("Expected a Unicode fixture encoding.")
            throw SelectedTextCopyWriter.WriteError.invalidText
        }
    }

    private func writeWithUnconfirmedParentSync(
        _ attempt: ScratchTabs.FirstSaveAttempt, _ url: URL
    ) async throws -> SelectedTextCopyWriter.FirstSaveReceipt {
        var syncAttempts = 0
        let receipt = try SelectedTextCopyWriter.writeFirstSave(
            attempt, to: url, afterPublication: {}, syncPublishedParent: { _ in
                syncAttempts += 1
                #expect(FileManager.default.fileExists(atPath: url.path), "Inject the failure after publication is visible.")
                throw SelectedTextCopyWriter.WriteError.accessDenied
            }
        )
        #expect(syncAttempts == 1)
        return receipt
    }

    private func unexpectedWriter(_: ScratchTabs.FirstSaveAttempt, _: URL) async throws -> SelectedTextCopyWriter.FirstSaveReceipt {
        Issue.record("The new-file writer must not run without a current request and a permitted target.")
        throw CancellationError()
    }

    private func hiddenWindow() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @MainActor
    private struct Fixture {
        let directory: URL
        let store: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue
        let session: WorkspaceSession
        var file: URL { directory.appending(path: "synthetic.md") }
        var original: URL { directory.appending(path: "original.md") }
        var access: SelectedOpenAccess { SelectedOpenAccess(url: file, needsStop: false) }

        init(afterCheckpoint: (@MainActor @Sendable () -> Void)? = nil) throws {
            let canonicalPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
            let path = try #require(canonicalPath)
            defer { free(path) }
            directory = URL(filePath: String(cString: path), directoryHint: .isDirectory)
                .appending(path: "hazakura-first-save-\(UUID())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            self.store = store
            if let afterCheckpoint {
                queue = RecoveryCheckpointQueue(backend: .init(
                    checkpoint: { draft in
                        try await store.checkpoint(draft)
                        await afterCheckpoint()
                    },
                    candidates: { try await store.drafts() },
                    discardConfirmed: { try await store.discardConfirmed($0) },
                    discardExact: { try await store.discard($0) }
                ))
            } else {
                queue = RecoveryCheckpointQueue(store: store)
            }
            session = WorkspaceSession(source: "合成サンプル", recovery: queue)
        }

        func remove() {
            let resolved = directory.resolvingSymlinksInPath()
            if resolved.path == directory.path { try? FileManager.default.removeItem(at: resolved) }
        }
    }
}
