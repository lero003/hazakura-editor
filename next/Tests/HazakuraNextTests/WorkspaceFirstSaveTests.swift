import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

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
        #expect(session.fileNotice != nil)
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

    private func unexpectedWriter(_: ScratchTabs.FirstSaveAttempt, _: URL) async throws -> SelectedTextCopyWriter.FirstSaveReceipt {
        Issue.record("The first-save writer must not run without a current request and committed input.")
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
        var access: SelectedOpenAccess { SelectedOpenAccess(url: file) }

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
