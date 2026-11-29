import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceOriginalSaveTests {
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
        #expect(session.canSaveOriginal)
        #expect(session.canSaveCopy && session.canExport)
        let started = session.requestOriginalSave(write: { attempt, url in
            try #require(attempt.documentID == id && attempt.draft == draft)
            try #require(url == fixture.file)
            let reopened = DraftRecoveryStore(directory: fixture.recoveryDirectory)
            try #require(try await reopened.drafts() == [draft])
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
        #expect(try await store.drafts() == [draft])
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
        let notice = try #require(session.fileNotice)
        #expect(notice.contains(conflict ? "原本が変わった" : "その後の入力は未保存"))
        #expect(session.canCompareOriginal)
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

    private func openForEditing(_ url: URL, in session: WorkspaceSession) async throws -> UUID {
        let previous = session.tabs.selectedID
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { SelectedOpenAccess(url: url) })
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
