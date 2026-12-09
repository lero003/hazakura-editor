import AppKit
import Darwin
@testable import HazakuraNext
import HazakuraNextCore
import HazakuraNextEditor
import Foundation
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceRecoveryTests {
    @Test func savesTheWholeRecoveryRecordWithoutOpeningOrChangingIt() async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer {
            let resolved = folder.resolvingSymlinksInPath()
            if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
        }
        let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
        let store = DraftRecoveryStore(directory: directory)
        let session = WorkspaceSession(source: "編集中ではない原稿", recovery: RecoveryCheckpointQueue(store: store))
        let source = "\u{FEFF}" + String(repeating: "あ", count: EditorSourceAdmission.maximumParagraphBytes / 3 + 1) + "\r\nか\u{3099}\r末尾\n"
        let draft = RecoveryDraft(id: UUID(), revision: 2, source: source)
        try await store.checkpoint(draft)
        let manifest = directory.appending(path: "drafts.manifest")
        let before = try Data(contentsOf: manifest)
        let selectedID = session.tabs.selectedID
        session.requestRecovery()
        let candidates = try await session.recoveryCandidates()
        let candidate = try #require(candidates.first)
        let destination = folder.appending(path: "復旧.txt")
        #expect(session.restore(candidate) == .exceedsEditorLimit(.paragraphTooLong))
        try await session.writeRecoveryCopy(candidate, to: destination)
        #expect(try Data(contentsOf: destination) == Data(source.utf8))
        #expect(try Data(contentsOf: manifest) == before)
        #expect(session.tabs.selectedID == selectedID)
        #expect(session.tabs.tabs.count == 1)
        #expect(session.showsRecovery)

        await #expect(throws: SelectedTextCopyWriter.WriteError.alreadyExists) {
            try await session.writeRecoveryCopy(candidate, to: destination)
        }
        #expect(try Data(contentsOf: destination) == Data(source.utf8))
        #expect(try Data(contentsOf: manifest) == before)

        let afterDismissal = folder.appending(path: "閉じた後.txt")
        var presentationChecks = 0
        await #expect(throws: CancellationError.self) {
            try await session.writeRecoveryCopy(candidate, to: afterDismissal) {
                presentationChecks += 1
                return presentationChecks == 1
            }
        }
        #expect(presentationChecks == 2)
        #expect(!FileManager.default.fileExists(atPath: afterDismissal.path))
    }

    @Test func fullTabsRefuseRestoreButAllowSavingTheWholeRecoveryRecord() async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer {
            let resolved = folder.resolvingSymlinksInPath()
            if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
        }
        let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
        let store = DraftRecoveryStore(directory: directory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "元のタブ", recovery: queue)
        let stored = RecoveryDraft(id: UUID(), revision: 2, source: "\u{FEFF}# 復旧原稿\r\nか\u{3099}\r末尾📝\n")
        try #require(EditorSourceAdmission.rejection(for: stored.source) == nil)
        try await store.checkpoint(stored)

        let selectedID = try #require(session.tabs.selectedID)
        for _ in session.tabs.tabs.count..<ScratchTabs.limit { session.newTab() }
        let otherID = try #require(session.tabs.selectedID)
        try #require(otherID != selectedID && session.tabs.tabs.count == ScratchTabs.limit)
        session.applyCommittedSource("選択中の未保存原稿\r\n", to: selectedID)
        session.applyCommittedSource("別タブの未保存原稿\n", to: otherID)
        session.selectTab(selectedID)
        try #require(session.tabs.selectedID == selectedID)
        await queue.waitForCurrentWorker()
        let tabs = session.tabs.tabs
        let activeDrafts = session.tabs.recoveryDrafts
        try #require(activeDrafts.count == 2)
        try #require(activeDrafts.allSatisfy { queue.hasCheckpointed($0) })
        let manifest = directory.appending(path: "drafts.manifest")
        let manifestBefore = try Data(contentsOf: manifest)

        session.requestRecovery()
        try #require(session.showsRecovery)
        let candidates = try await session.recoveryCandidates()
        try #require(candidates == [stored])
        let candidate = try #require(candidates.first)
        #expect(session.canRestoreRecoveryDraft == false)
        #expect(session.restore(candidate) == .unavailable)
        let destination = folder.appending(path: "復旧.txt")
        try await session.writeRecoveryCopy(candidate, to: destination)

        #expect(try Data(contentsOf: destination) == Data(stored.source.utf8))
        #expect(session.tabs.selectedID == selectedID)
        #expect(session.tabs.tabs.map(\.id) == tabs.map(\.id))
        #expect(session.tabs.tabs.map { Data($0.document.source.utf8) } == tabs.map { Data($0.document.source.utf8) })
        #expect(session.tabs.tabs.map(\.document.revision) == tabs.map(\.document.revision))
        #expect(session.tabs.tabs.map(\.isDirty) == tabs.map(\.isDirty))
        #expect(session.tabs.recoveryDrafts == activeDrafts)
        #expect(session.showsRecovery)
        await queue.waitForCurrentWorker()
        #expect(try Data(contentsOf: manifest) == manifestBefore)
        #expect(try await session.recoveryCandidates() == [stored])
    }

    @Test(arguments: [EditorSourceAdmission.Rejection.paragraphTooLong, .tooManyLines])
    func rejectsRecoveryBeyondEditorLimitsWithoutConsumingIt(_ rejection: EditorSourceAdmission.Rejection) async throws {
        let source = switch rejection {
        case .paragraphTooLong: String(repeating: "あ", count: EditorSourceAdmission.maximumParagraphBytes / 3 + 1)
        case .tooManyLines: String(repeating: "\r\n", count: EditorSourceAdmission.maximumLineCount)
        }
        let draft = RecoveryDraft(id: UUID(), revision: 2, source: source)
        let backend = RecoveryFixture(drafts: [draft])
        let queue = backend.makeQueue()
        let session = WorkspaceSession(source: "元のタブ", recovery: queue)
        let selected = session.tabs.selectedID
        session.requestRecovery()
        let candidates = try await session.recoveryCandidates()
        let candidate = try #require(candidates.first)

        #expect(session.restore(candidate) == .exceedsEditorLimit(rejection))
        #expect(session.tabs.selectedID == selected)
        #expect(session.tabs.tabs.count == 1)
        #expect(session.tabs.selectedTab?.document.source == "元のタブ")
        #expect(session.showsRecovery)
        await queue.waitForCurrentWorker()
        #expect(try await session.recoveryCandidates() == [draft])
        #expect(await backend.records() == [draft])
    }

    @Test func rejectsAnOutdatedRecoveryCopyWithoutPublishingIt() async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer {
            let resolved = folder.resolvingSymlinksInPath()
            if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
        }
        let store = DraftRecoveryStore(directory: folder.appending(path: "recovery", directoryHint: .isDirectory))
        let session = WorkspaceSession(source: "", recovery: RecoveryCheckpointQueue(store: store))
        let stored = RecoveryDraft(id: UUID(), revision: 2, source: "か\u{3099}\r\n")
        try await store.checkpoint(stored)
        session.requestRecovery()
        let destination = folder.appending(path: "復旧.txt")
        let variants = [RecoveryDraft(id: stored.id, revision: 1, source: stored.source),
                        RecoveryDraft(id: stored.id, revision: 2, source: "が\r\n")]
        for variant in variants {
            await #expect(throws: WorkspaceSession.RecoveryCopyError.candidateChanged) {
                try await session.writeRecoveryCopy(variant, to: destination)
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
        #expect(try await store.drafts() == [stored])
    }

    @Test func originalSaveRequiresAnExactStoredSnapshotEvenWhenItsRevisionWasAcknowledged() async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer {
            let resolved = folder.resolvingSymlinksInPath()
            if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
        }
        let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
        let store = DraftRecoveryStore(directory: directory)
        let queue = RecoveryCheckpointQueue(store: store)
        let url = folder.appending(path: "原本.md")
        let initialBytes = Data("\u{FEFF}原本\r\n次の行\n".utf8)
        try initialBytes.write(to: url, options: .withoutOverwriting)
        let file = try await SelectedTextFile.read(from: url)
        var tabs = ScratchTabs(source: "")
        let opened = tabs.openEditable(file)
        let id = try #require(opened)
        let committed = tabs.applyCommittedSource("が\r\n次の行\n", to: id)
        let target = try #require(committed)
        let attempt = try #require(tabs.prepareOriginalSave(for: id))
        queue.enqueue(target)
        await queue.waitForCurrentWorker()
        try #require(queue.hasCheckpointed(target))

        let differentBytes = RecoveryDraft(id: target.id, revision: target.revision, source: "か\u{3099}\r\n次の行\n")
        await #expect(throws: DraftRecoveryStore.StoreError.revisionConflict) {
            try await queue.checkpointBeforeOriginalSave(differentBytes) {}
        }
        #expect(try Data(contentsOf: url) == initialBytes)
        #expect(try await store.drafts() == [target])

        try await queue.checkpointBeforeOriginalSave(attempt.draft) {}
        #expect(queue.failure == nil)
        let receipt = try await OriginalFileWriter.save(attempt, at: url)
        guard case .saved = receipt.outcome else { Issue.record("Expected a verified original replacement"); return }
        #expect(try Data(contentsOf: url) == Data("\u{FEFF}が\r\n次の行\n".utf8))
        let reopened = DraftRecoveryStore(directory: directory)
        #expect(try await reopened.drafts() == [target])
    }

    @Test func retryAfterRecoveryLockContentionPreservesBothDraftsUntilTheNewRevisionIsWritten() async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer {
            let resolved = folder.resolvingSymlinksInPath()
            if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
        }
        let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
        let store = DraftRecoveryStore(directory: directory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "初期値", recovery: queue)
        let id = try #require(session.tabs.selectedID)
        let other = RecoveryDraft(id: UUID(), revision: 1, source: "別の復旧記録\n")
        try await store.checkpoint(other)
        session.applyCommittedSource("前の確定版\r\n", to: id)
        let previous = try #require(session.tabs.recoveryDraft(for: id))
        await queue.waitForCurrentWorker()
        try #require(session.selectedRecoveryStatus == .checkpointed)
        let manifest = directory.appending(path: "drafts.manifest")
        let savedBytes = try Data(contentsOf: manifest)

        let latest: RecoveryDraft
        do {
            // Hold the real store lock through its bounded wait. No sleep determines the ordering.
            let fd = open(directory.appending(path: "drafts.lock").path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            try #require(fd >= 0)
            defer { _ = Darwin.close(fd) }
            try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
            session.applyCommittedSource("\u{FEFF}か\u{3099}\r\n次の行\n末尾\r", to: id)
            latest = try #require(session.tabs.recoveryDraft(for: id))
            await withTaskGroup(of: Void.self) { group in
                // A blocking-lock regression must fail rather than stall the test runner.
                group.addTask {
                    do { try await Task.sleep(for: .seconds(10)) }
                    catch { return }
                    Issue.record("The recovery worker did not return while the lock was held.")
                    _ = flock(fd, LOCK_UN)
                }
                defer { group.cancelAll() }
                await queue.waitForCurrentWorker()
            }
            try #require(session.canOfferRecoveryCheckpointRetry)
            #expect(session.selectedRecoveryStatus == .unconfirmed)
            #expect(try Data(contentsOf: manifest) == savedBytes)
        }

        #expect(try await store.drafts() == [other, previous])
        session.retryRecoveryCheckpoints()
        await queue.waitForCurrentWorker()
        #expect(session.selectedRecoveryStatus == .checkpointed)
        #expect(queue.failure == nil)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDraft(for: id) == latest)
        let reopened = DraftRecoveryStore(directory: directory)
        #expect(try await reopened.drafts() == [other, latest])
    }

    @Test func closingAfterRescuePreservesTheDistinctCommittedDraftOnDisk() async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer {
            let resolved = folder.resolvingSymlinksInPath()
            if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
        }
        let store = DraftRecoveryStore(directory: folder.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "初期値", recovery: queue)
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("採用前の確定原稿\r\n", to: documentID)
        let draft = try #require(session.tabs.recoveryDraft(for: documentID))
        await queue.waitForCurrentWorker()
        try #require(try await store.drafts() == [draft])

        let editor = NSTextView()
        try #require(session.beginAssistCommit(documentID: documentID, editor: editor, sourceBeforeEdit: draft.source))
        editor.string = "モデルには未反映の本文\r\n"
        session.finishAssistCommit(confirmed: false)
        session.requestAssistRescueCopy()
        let requestID = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(requestID))
        let destination = folder.appending(path: "rescue.md")
        await session.writeRequestedCopy(requestID, to: destination)
        let receiptID = try #require(session.currentAssistRescueReceiptID())

        #expect(session.closeAfterAssistRescue(receiptID))
        #expect(session.tabs.tabs.isEmpty)
        #expect(!session.hasUnconfirmedAssistEdit)
        #expect(try await store.drafts() == [draft])
        let rescued = try await SelectedTextFile.read(from: destination)
        #expect(rescued.source.utf8.elementsEqual(editor.string.utf8))
        session.requestRecovery()
        #expect(try await session.recoveryCandidates() == [draft])
    }

    @Test func quitCannotReplaceApprovedWindowCloseBeforeCleanupStarts() async throws {
        let backend = RecoveryFixture(suspendCleanup: true)
        let probe = RecoveryExitProbe()
        let delegate = probe.makeDelegate(recovery: backend.makeQueue())
        let window = delegate.prepareWindow()
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("編集済み", to: id)
        #expect(!delegate.windowShouldClose(window))
        let approval = try #require(probe.completions.first)
        approval(true)
        let cleanup = try #require(delegate.exitCleanupTask)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateCancel)
        #expect(probe.completions.count == 1)
        await backend.waitForCleanup()
        await backend.finishCleanup(success: true)
        await cleanup.value
        #expect(delegate.session == nil)
        #expect(probe.replies.isEmpty)
    }

    @Test func nativeCompositionDuringQuitCleanupPreservesTheDraftAndRestagesRecovery() async throws {
        let backend = RecoveryFixture(suspendCleanup: true)
        let queue = backend.makeQueue()
        let probe = RecoveryExitProbe()
        let delegate = probe.makeDelegate(recovery: queue)
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定済み原稿", to: id)
        let draft = try #require(session.tabs.recoveryDraft(for: id))
        await queue.waitForCurrentWorker()
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        try #require(delegate.applicationShouldTerminate(.shared) == .terminateLater)
        let approval = try #require(probe.completions.first)
        approval(true)
        let cleanup = try #require(delegate.exitCleanupTask)
        await backend.waitForCleanup()

        view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText() && !session.tabs.isComposing)
        await backend.finishCleanup(success: true)
        await cleanup.value
        #expect(probe.replies == [false])
        #expect(delegate.session === session)
        #expect(view.hasMarkedText())
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        await queue.waitForCurrentWorker()
        #expect(await backend.records() == [draft])
        #expect(session.exitNotice != nil)
    }

    @Test func quitRepliesOnceOnlyAfterApprovedCleanup() async throws {
        let backend = RecoveryFixture(suspendCleanup: true)
        let probe = RecoveryExitProbe()
        let delegate = probe.makeDelegate(recovery: backend.makeQueue())
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("編集済み", to: id)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateLater)
        let approval = try #require(probe.completions.first)
        approval(true)
        let cleanup = try #require(delegate.exitCleanupTask)
        await backend.waitForCleanup()
        approval(true)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateLater)
        #expect(!delegate.windowShouldClose(window))
        #expect(probe.replies.isEmpty)
        await backend.finishCleanup(success: true)
        await cleanup.value
        #expect(probe.replies == [true])
        approval(true)
        #expect(probe.replies == [true])
    }

    @Test func cancelledConsentCannotDiscardTheSameRevisionAfterASecondRequest() async throws {
        let session = WorkspaceSession(source: "原稿")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("編集済み", to: id)
        session.prepareTabClose()
        let stale = try #require(session.pendingDiscard?.id)
        #expect(session.resolveTabDiscard(stale, discard: false) == nil)
        #expect(session.resolveTabDiscard(stale, discard: true) == nil)
        session.prepareTabClose()
        let current = try #require(session.pendingDiscard?.id)
        #expect(stale != current)
        #expect(session.resolveTabDiscard(stale, discard: true) == nil)
        #expect(session.resolveTabDiscard(stale, discard: false) == nil)
        #expect(session.tabs.selectedID == id)
        #expect(session.pendingDiscard?.id == current)
        let accepted = try #require(session.resolveTabDiscard(current, discard: true))
        await accepted.value
        #expect(session.tabs.tabs.isEmpty)
        #expect(session.pendingDiscard == nil)
    }

    @Test func approvalAfterEditingConsumesTheRequestWithoutDiscardingTheNewRevision() async throws {
        let backend = RecoveryFixture()
        let recovery = backend.makeQueue()
        let session = WorkspaceSession(source: "原稿", recovery: recovery)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確認時の原稿", to: id)
        session.prepareTabClose()
        let request = try #require(session.pendingDiscard?.id)
        session.applyCommittedSource("確認後に確定した原稿", to: id)
        let latest = try #require(session.tabs.recoveryDraft(for: id))
        await recovery.waitForCurrentWorker()

        #expect(session.resolveTabDiscard(request, discard: true) == nil)
        #expect(session.pendingDiscard == nil)
        #expect(session.canRequestTabClose)
        #expect(session.exitNotice != nil)
        #expect(session.tabs.recoveryDraft(for: id) == latest)
        #expect(await backend.records() == [latest])
    }

    @Test func startupWithoutRecoveryStillAllowsExplicitScratchDiscard() async throws {
        let session = WorkspaceSession(source: "原稿", recoveryUnavailable: true)
        let id = try #require(session.tabs.selectedID)
        #expect(session.recoveryUnavailable)
        session.applyCommittedSource("編集済み", to: id)
        session.requestRecovery()
        #expect(!session.showsRecovery)
        session.prepareTabClose()
        let request = try #require(session.pendingDiscard?.id)
        let started = session.resolveTabDiscard(request, discard: true)
        let task = try #require(started)
        await task.value
        #expect(session.tabs.tabs.isEmpty)
    }

    @Test func explicitRestoreOpensAnIndependentCopyAndLeavesTheCandidateIntact() async throws {
        let prior = RecoveryDraft(id: UUID(), revision: 7, source: "# か\u{3099}\r\n")
        let backend = RecoveryFixture(drafts: [prior])
        let queue = backend.makeQueue()
        let session = WorkspaceSession(source: "サンプル", recovery: queue)
        let originalTab = try #require(session.tabs.selectedID)
        #expect(session.restore(prior) == .unavailable)
        #expect(session.tabs.tabs.count == 1)

        session.requestRecovery()
        #expect(session.showsRecovery)
        let candidates = try await session.recoveryCandidates()
        let candidate = try #require(candidates.first)
        #expect(session.restore(candidate) == .restored)
        #expect(session.tabs.selectedID != originalTab)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(prior.source.utf8) == true)
        #expect(session.tabs.tabs.first?.document.source == "サンプル")
        await queue.waitForCurrentWorker()
        #expect(try await session.recoveryCandidates() == [prior])
        let duplicated = await backend.records()
        #expect(duplicated.count == 2)
        #expect(duplicated.contains(prior))
    }

    @Test func onlyCommittedNativeTextIsRecoveredByANewSession() async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
        let source = "か\u{3099}\r\n"
        let committed = source + "仮名"
        let saved: RecoveryDraft
        do {
            let lease = try DraftRecoveryStore.claimApplicationSession(in: directory)
            defer { withExtendedLifetime(lease) {} }
            let store = DraftRecoveryStore(directory: directory)
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: source, recovery: queue)
            let id = try #require(session.tabs.selectedID)
            let coordinator = TextKitEditor(initialText: source, documentID: id,
                                            canEdit: { session.canEditSource },
                                            onCompositionChange: { session.tabs.setComposing($0, in: id) }) { text in
                session.applyCommittedSource(text, to: id)
            }.makeCoordinator()
            let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            let editor = try #require(scroll.documentView as? NSTextView)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                  styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close(); withExtendedLifetime(coordinator) {} }
            window.contentView = scroll
            session.window = window
            try #require(window.firstResponder === editor)
            let selection = NSRange(location: NSNotFound, length: 0)
            editor.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            editor.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
            try #require(editor.hasMarkedText() && session.tabs.isComposing)
            #expect(editor.string.utf8.elementsEqual((source + "かな").utf8))
            #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
            #expect(session.selectedRecoveryStatus == nil)
            await queue.waitForCurrentWorker()
            #expect(try await store.drafts().isEmpty)

            editor.insertText("仮名", replacementRange: selection)
            try #require(!editor.hasMarkedText() && !session.tabs.isComposing)
            #expect(session.selectedRecoveryStatus == .unconfirmed)
            saved = try #require(session.tabs.recoveryDraft(for: id))
            #expect(saved.source.utf8.elementsEqual(committed.utf8))
            await queue.waitForCurrentWorker()
            try #require(session.selectedRecoveryStatus == .checkpointed)
        }

        let lease = try DraftRecoveryStore.claimApplicationSession(in: directory)
        defer { withExtendedLifetime(lease) {} }
        let store = DraftRecoveryStore(directory: directory)
        let queue = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "別セッションの原稿", recovery: queue)
        let initialTabID = try #require(session.tabs.selectedID)
        session.requestRecovery()
        let candidates = try await session.recoveryCandidates()
        try #require(candidates == [saved])
        let candidate = try #require(candidates.first)
        try #require(session.restore(candidate) == .restored)
        let restoredID = try #require(session.tabs.selectedID)
        #expect(restoredID != initialTabID)
        #expect(session.tabs.tabs.first(where: { $0.id == initialTabID })?.document.source == "別セッションの原稿")
        let restored = try #require(session.tabs.recoveryDraft(for: restoredID))
        #expect(restored.id != saved.id)
        #expect(restored.source.utf8.elementsEqual(committed.utf8))
        await queue.waitForCurrentWorker()
        #expect(try await session.recoveryCandidates() == [saved])
        #expect(try await store.drafts().contains(restored))
    }

    @Test func nativeCompositionBlocksRecoveryRequestAndRestoreBeforeModelNotification() async throws {
        let prior = RecoveryDraft(id: UUID(), revision: 7, source: "以前の原稿\r\n")
        let backend = RecoveryFixture(drafts: [prior])
        let recovery = backend.makeQueue()
        let delegate = ScratchApplicationDelegate(source: "原稿", recovery: recovery)
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の確定原稿", to: id)
        let active = try #require(session.tabs.recoveryDraft(for: id))
        await recovery.waitForCurrentWorker()
        try #require(session.selectedRecoveryStatus == .checkpointed)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))

        func markText() {
            view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        markText()
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        session.requestRecovery()
        #expect(!session.showsRecovery)
        #expect(session.selectedRecoveryStatus == nil)
        #expect(view.hasMarkedText())

        view.unmarkText()
        session.requestRecovery()
        try #require(session.showsRecovery)
        let candidate = try #require(try await session.recoveryCandidates().first)
        markText()
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        let ranges = [view.selectedRange(), view.markedRange()]
        #expect(session.restore(candidate) == .unavailable)
        #expect(session.showsRecovery)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDrafts == [active])
        #expect(window.firstResponder === view)
        #expect([view.selectedRange(), view.markedRange()] == ranges)
        #expect(Set(await backend.records().map(\.id)) == [prior.id, active.id])

        view.unmarkText()
        #expect(session.selectedRecoveryStatus == .checkpointed)
        try #require(session.tabs.selectedID == id)
        #expect(session.restore(candidate) == .restored)
        #expect(session.tabs.selectedID != id)
        #expect(session.tabs.selectedTab?.document.source == prior.source)
        await recovery.waitForCurrentWorker()
        #expect(await backend.records().contains(prior))
    }

    @Test(arguments: [false, true])
    func candidateDeletionIsRejectedDuringComposition(_ native: Bool) async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftRecoveryStore(directory: folder.appending(path: "recovery", directoryHint: .isDirectory))
        let candidate = RecoveryDraft(id: UUID(), revision: 2, source: "退避した原稿\r\n")
        let unrelated = RecoveryDraft(id: UUID(), revision: 1, source: "別の記録")
        try await store.checkpoint(candidate)
        try await store.checkpoint(unrelated)
        let delegate = ScratchApplicationDelegate(source: "手元の原稿", recovery: RecoveryCheckpointQueue(store: store))
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let documentID = try #require(session.tabs.selectedID)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        session.requestRecovery()
        let listed = try await session.recoveryCandidates()
        let reviewed = try #require(listed.first { $0.id == candidate.id })
        if native {
            view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            try #require(view.hasMarkedText() && !session.tabs.isComposing)
        } else {
            session.tabs.setComposing(true, in: documentID)
        }
        let ranges = [view.selectedRange(), view.markedRange()]

        #expect(!session.recoveryDeletionInputIsCommitted)
        await #expect(throws: WorkspaceSession.RecoveryCandidateDeletionError.uncommittedInput) {
            try await session.forgetRecoveryCandidate(reviewed)
        }
        #expect(try await store.drafts() == listed)
        #expect(session.tabs.selectedID == documentID)
        #expect(session.tabs.selectedTab?.document.source == "手元の原稿")
        #expect(window.firstResponder === view)
        #expect([view.selectedRange(), view.markedRange()] == ranges)

        if native { view.unmarkText() } else { session.tabs.setComposing(false, in: documentID) }
        #expect(session.recoveryDeletionInputIsCommitted)
        #expect(try await store.drafts() == listed)
        let refreshed = try await session.recoveryCandidates()
        let confirmedAgain = try #require(refreshed.first { $0.id == candidate.id })
        try await session.forgetRecoveryCandidate(confirmedAgain)
        #expect(try await store.drafts() == [unrelated])
    }

    enum ChangeWhileWaitingToDelete: CaseIterable {
        case composition, sheetDismissed
    }

    @Test(arguments: ChangeWhileWaitingToDelete.allCases)
    func candidateDeletionRechecksTheSessionAfterWaitingForACheckpoint(_ change: ChangeWhileWaitingToDelete) async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftRecoveryStore(directory: folder.appending(path: "recovery", directoryHint: .isDirectory))
        let candidate = RecoveryDraft(id: UUID(), revision: 2, source: "退避した原稿")
        try await store.checkpoint(candidate)
        let began = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer { began.continuation.finish(); release.continuation.finish() }
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { draft in
                began.continuation.finish()
                for await _ in release.stream {}
                try await store.checkpoint(draft)
            },
            candidates: { try await store.drafts() },
            discardConfirmed: { try await store.discardConfirmed($0) },
            discardExact: { try await store.discard($0) }
        ))
        let session = WorkspaceSession(source: "原稿", recovery: queue)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定した原稿", to: id)
        let live = try #require(session.tabs.recoveryDraft(for: id))
        for await _ in began.stream {}
        session.requestRecovery()
        let listed = try await session.recoveryCandidates()
        let reviewed = try #require(listed.first { $0.id == candidate.id })
        let deletion = Task.immediate { @MainActor in try await session.forgetRecoveryCandidate(reviewed) }

        switch change {
        case .composition: session.tabs.setComposing(true, in: id)
        case .sheetDismissed: session.showsRecovery = false
        }
        release.continuation.finish()
        switch change {
        case .composition:
            await #expect(throws: WorkspaceSession.RecoveryCandidateDeletionError.uncommittedInput) { try await deletion.value }
        case .sheetDismissed:
            await #expect(throws: CancellationError.self) { try await deletion.value }
        }
        let retained = try await store.drafts()
        #expect(retained.count == 2)
        #expect(retained.contains(reviewed) && retained.contains(live))
        #expect(queue.hasCheckpointed(live))
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDraft(for: id) == live)
    }

    enum CandidateAtConfirmation: CaseIterable {
        case same, older, newer, differentBytes, missing
    }

    @Test(arguments: CandidateAtConfirmation.allCases)
    func candidateDeletionRequiresTheExactReviewedSnapshot(_ state: CandidateAtConfirmation) async throws {
        let folder = try makeRecoveryFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DraftRecoveryStore(directory: folder.appending(path: "recovery", directoryHint: .isDirectory))
        let candidate = RecoveryDraft(id: UUID(), revision: 2, source: "が\r\n")
        let other = RecoveryDraft(id: UUID(), revision: 1, source: "別の記録")
        try await store.checkpoint(candidate)
        try await store.checkpoint(other)
        let session = WorkspaceSession(source: "開いている原稿", recovery: RecoveryCheckpointQueue(store: store))
        session.requestRecovery()
        let listed = try await session.recoveryCandidates()
        let reviewed = try #require(listed.first { $0.id == candidate.id })
        let replacement: RecoveryDraft? = switch state {
        case .same: reviewed
        case .older: RecoveryDraft(id: reviewed.id, revision: 1, source: reviewed.source)
        case .newer: RecoveryDraft(id: reviewed.id, revision: 3, source: reviewed.source)
        case .differentBytes: RecoveryDraft(id: reviewed.id, revision: 2, source: "か\u{3099}\r\n")
        case .missing: nil
        }
        if state != .same {
            try #require(try await store.discard(reviewed))
            if let replacement { try await store.checkpoint(replacement) }
        }

        if state == .same {
            try await session.forgetRecoveryCandidate(reviewed)
            #expect(try await store.drafts() == [other])
        } else {
            await #expect(throws: RecoveryCheckpointQueue.QueueError.candidateChanged) {
                try await session.forgetRecoveryCandidate(reviewed)
            }
            #expect(try await store.drafts() == [other] + (replacement.map { [$0] } ?? []))
        }
        #expect(session.tabs.selectedTab?.document.source == "開いている原稿")
    }

    private func makeRecoveryFixtureFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(root)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-recovery-workspace-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    @Test(arguments: [true, false])
    func tabDiscardWaitsForCleanupAndOnlyClosesOnSuccess(cleanupSucceeds: Bool) async throws {
        let backend = RecoveryFixture(suspendCleanup: true)
        let queue = backend.makeQueue()
        let session = WorkspaceSession(source: "原稿", recovery: queue)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("変更済み", to: id)
        await queue.waitForCurrentWorker()
        #expect(await backend.records().count == 1)
        #expect(session.canRequestTabClose)
        session.prepareTabClose()
        let cancelled = try #require(session.pendingDiscard?.id)
        #expect(!session.canRequestTabClose)
        #expect(session.tabs.selectedID == id)
        #expect(session.resolveTabDiscard(cancelled, discard: false) == nil)
        #expect(session.tabs.selectedID == id)
        #expect(await backend.records().count == 1)
        session.prepareTabClose()
        let request = try #require(session.pendingDiscard?.id)
        let started = session.resolveTabDiscard(request, discard: true)
        let task = try #require(started)
        #expect(session.isBusy)
        #expect(session.resolveTabDiscard(request, discard: true) == nil)
        await backend.waitForCleanup()
        #expect(session.tabs.selectedTab?.document.source == "変更済み")
        await backend.finishCleanup(success: cleanupSucceeds)
        await task.value
        #expect(!session.isBusy)
        #expect(session.tabs.tabs.isEmpty == cleanupSucceeds)
        #expect((session.exitNotice == nil) == cleanupSucceeds)
        #expect(session.resolveTabDiscard(request, discard: true) == nil)
        #expect(await backend.records().isEmpty == cleanupSucceeds)
    }

    @Test func staleExitDoesNotCloseAndRestagesUnchangedDraftsAfterCleanup() async throws {
        let backend = RecoveryFixture(suspendCleanup: true)
        let queue = backend.makeQueue()
        let session = WorkspaceSession(source: "原稿", recovery: queue)
        let firstID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("先の原稿", to: firstID)
        session.newTab()
        let secondID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("別の原稿", to: secondID)
        await queue.waitForCurrentWorker()
        let reserved = session.reserveExitDiscard()
        let confirmed = try #require(reserved)
        var accepted: Bool?
        let cleanup = Task {
            await session.finishExitDiscard(confirmed) { ready in
                #expect(session.isDiscarding)
                accepted = ready
            }
        }
        await backend.waitForCleanup()
        // Simulate a native callback arriving while the authorization is being processed.
        session.applyCommittedSource("さらに変更", to: firstID)
        await backend.finishCleanup(success: true)
        await cleanup.value
        #expect(accepted == false)
        #expect(session.tabs.tabs.map(\.document.source) == ["さらに変更", "別の原稿"])
        await queue.waitForCurrentWorker()
        let recovered = await backend.records()
        #expect(Set(recovered.map(\.source)) == ["さらに変更", "別の原稿"])
        #expect(session.exitNotice != nil)
    }
}

@MainActor
private final class RecoveryExitProbe {
    var completions: [@MainActor (Bool) -> Void] = []
    var replies: [Bool] = []

    func makeDelegate(recovery: RecoveryCheckpointQueue) -> ScratchApplicationDelegate {
        ScratchApplicationDelegate(source: "原稿", recovery: recovery, presentExit: { _, _, _, finish in
            self.completions.append(finish)
        }, replyToQuit: { _, allow in
            self.replies.append(allow)
        })
    }
}

private actor RecoveryFixture {
    enum Failure: Error { case cleanup }

    private var drafts: [UUID: RecoveryDraft]
    private let suspendCleanup: Bool
    private var continuation: CheckedContinuation<Bool, Never>?
    private var ready: CheckedContinuation<Void, Never>?

    init(drafts: [RecoveryDraft] = [], suspendCleanup: Bool = false) {
        self.drafts = Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0) })
        self.suspendCleanup = suspendCleanup
    }

    @MainActor func makeQueue() -> RecoveryCheckpointQueue {
        RecoveryCheckpointQueue(backend: .init(
            checkpoint: { await self.checkpoint($0) },
            candidates: { await self.records() },
            discardConfirmed: { try await self.discard($0) }
        ))
    }

    func records() -> [RecoveryDraft] { Array(drafts.values) }

    private func checkpoint(_ draft: RecoveryDraft) { drafts[draft.id] = draft }

    private func discard(_ confirmed: [RecoveryDraft]) async throws {
        if suspendCleanup {
            let success = await withCheckedContinuation { continuation in
                self.continuation = continuation
                ready?.resume()
                ready = nil
            }
            guard success else { throw Failure.cleanup }
        }
        for draft in confirmed { drafts[draft.id] = nil }
    }

    func waitForCleanup() async {
        if continuation != nil { return }
        await withCheckedContinuation { ready = $0 }
    }

    func finishCleanup(success: Bool) {
        continuation?.resume(returning: success)
        continuation = nil
    }
}
