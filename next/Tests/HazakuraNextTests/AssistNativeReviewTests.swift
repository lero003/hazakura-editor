import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
@testable import HazakuraNextEditor
import Testing

@MainActor
struct AssistNativeReviewTests {
    @Test func aReviewedReplacementChangesOnlyThePinnedRangeAndCanBeUndoneOnce() async throws {
        let fixture = try Fixture(source: "冒頭\r\n古い本文\r\n末尾 👩‍💻")
        defer { fixture.window.contentView = nil }
        let range = NSRange(location: "冒頭\r\n".utf16.count, length: "古い本文".utf16.count)
        let after = "新しい本文"
        let expected = "冒頭\r\n新しい本文\r\n末尾 👩‍💻"
        let before = fixture.editor.string
        let layout = try #require(fixture.editor.textLayoutManager)
        let undoManager = try #require(fixture.editor.undoManager)
        fixture.editor.setSelectedRange(range)
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: before,
                                             selection: fixture.editor.selectedRange())
        let openingCallbackCount = fixture.commits.callbackCount
        await #expect(throws: AssistGenerationResponse.Failure.interrupted) {
            _ = try await request.prepareReview(
                response: AssistGenerationResponse(requestID: request.id, result: .failure(.interrupted))
            )
        }
        #expect(fixture.flow.review == nil)
        #expect(fixture.editor.string.utf8.elementsEqual(before.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.revision == 0)
        #expect(fixture.commits.callbackCount == openingCallbackCount)
        #expect(undoManager.canUndo == false)
        #expect(fixture.session.tabs.recoveryDrafts.isEmpty)

        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success(after))
        )
        #expect(fixture.flow.review == nil)
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: fixture.editor.string)
        #expect(fixture.editor.string.utf8.elementsEqual(before.utf8))
        #expect(fixture.session.tabs.recoveryDrafts.isEmpty)
        // Moving the caret does not retarget the review; the original selection is pinned.
        fixture.editor.setSelectedRange(NSRange(location: 0, length: 0))

        let receipt = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                                     origin: .syntheticFixture)
        #expect(receipt.reviewID == review.id)
        #expect(receipt.origin == .syntheticFixture)
        #expect(receipt.confirmation == .nativeCallback)
        #expect(receipt.documentID == fixture.documentID)
        #expect(receipt.selection == range)
        #expect(receipt.before == "古い本文")
        #expect(receipt.after == after)
        #expect(receipt.appliedRevision == 1)
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(fixture.session.tabs.recoveryDraft(for: fixture.documentID)?.source == expected)
        #expect(fixture.editor.textLayoutManager === layout)
        #expect(fixture.editor.undoManager === undoManager)
        #expect(throws: AssistProposalFlow.FlowError.inactive) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }

        undoManager.undo()
        #expect(fixture.editor.string.utf8.elementsEqual(before.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(before.utf8) == true)
        #expect(undoManager.canUndo == false)
        undoManager.redo()
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.revision == 3)
    }

    @Test(arguments: [false, true])
    func receiptRowsReconstructOnlyTheAppliedSelectionByteForByte(_ dropsNativeCallback: Bool) async throws {
        let prefix = "選択外の冒頭 👩‍💻 ["
        let before = "が \r\n保持\t行\n不可視: A\u{200B}B\r末尾\n"
        let after = "か\u{3099} \n保持\t行\n不可視: AB\r末尾"
        let suffix = "] 選択外の末尾\r\n"
        let fixture = try Fixture(source: prefix + before + suffix)
        defer { fixture.window.contentView = nil }
        let selection = NSRange(location: prefix.utf16.count, length: before.utf16.count)
        fixture.editor.setSelectedRange(selection)
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: fixture.editor.string,
                                             selection: fixture.editor.selectedRange())
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success(after))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: fixture.editor.string)
        if dropsNativeCallback { fixture.commits.dropNext = { _ in } }

        let receipt = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                                     origin: .syntheticFixture)
        #expect(receipt.confirmation == (dropsNativeCallback ? .reconciledFromEditor : .nativeCallback))
        #expect(receipt.selection == selection)
        #expect(receipt.rows == review.rows)
        #expect(receipt.before.utf8.elementsEqual(before.utf8))
        #expect(receipt.after.utf8.elementsEqual(after.utf8))
        let beforeRows = receipt.rows.filter { $0.beforeLine != nil }
        let afterRows = receipt.rows.filter { $0.afterLine != nil }
        #expect(reconstructBytes(beforeRows) == Array(before.utf8))
        #expect(reconstructBytes(afterRows) == Array(after.utf8))
        #expect(beforeRows.last?.ending == LineDiff.Row.Ending.lf)
        #expect(afterRows.last?.ending == LineDiff.Row.Ending.none)
        #expect(fixture.editor.string.utf8.elementsEqual((prefix + after + suffix).utf8))
        #expect(fixture.flow.review == nil)
    }

    private func reconstructBytes(_ rows: [LineDiff.Row]) -> [UInt8] {
        rows.flatMap { row -> [UInt8] in
            let ending: [UInt8] = switch row.ending {
            case .none: []
            case .lf: [0x0A]
            case .cr: [0x0D]
            case .crlf: [0x0D, 0x0A]
            }
            return Array(row.text.utf8) + ending
        }
    }

    @Test func unchangedBytesInAnotherTabDoNotAuthorizeTheReviewedReplacement() async throws {
        let fixture = try Fixture(source: "原稿")
        defer { fixture.window.contentView = nil }
        let source = fixture.editor.string
        let selection = NSRange(location: 0, length: source.utf16.count)
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: source, selection: selection)
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success("提案"))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: source)

        fixture.session.newTab()
        let otherID = try #require(fixture.session.tabs.selectedID)
        fixture.session.applyCommittedSource(source, to: otherID)
        #expect(otherID != fixture.documentID)
        #expect(throws: AssistNativeReview.ApplyError.editorUnavailable) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.session.tabs.tabs.first?.document.revision == 0)
    }

    @Test func aNonKeyWindowDoesNotApplyAReview() async throws {
        let fixture = try Fixture(source: "原稿")
        defer { fixture.window.contentView = nil }
        let source = fixture.editor.string
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: source,
                                             selection: NSRange(location: 0, length: source.utf16.count))
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success("提案"))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: source)
        fixture.window.reportsKey = false

        #expect(throws: AssistNativeReview.ApplyError.editorUnavailable) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.session.tabs.recoveryDrafts.isEmpty)
        #expect(fixture.flow.review == nil)
        fixture.window.reportsKey = true
        #expect(throws: AssistProposalFlow.FlowError.inactive) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
    }

    @Test func openingAPickerAfterReviewDoesNotApplyTheCandidate() async throws {
        let fixture = try Fixture(source: "原稿")
        defer { fixture.window.contentView = nil }
        let source = fixture.editor.string
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: source,
                                             selection: NSRange(location: 0, length: source.utf16.count))
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success("提案"))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: source)
        fixture.session.requestOpen()
        #expect(fixture.session.isBusy)

        #expect(throws: AssistNativeReview.ApplyError.editorUnavailable) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
        #expect(fixture.flow.review == nil)
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.editor.undoManager?.canUndo == false)
        #expect(fixture.session.tabs.recoveryDrafts.isEmpty)
    }

    @Test func declinesASyntheticEditWithACustomTextDelegateBeforeCallingIt() async throws {
        let fixture = try Fixture(source: "原稿")
        defer { fixture.window.contentView = nil }
        let source = fixture.editor.string
        let range = NSRange(location: 0, length: source.utf16.count)
        fixture.editor.setSelectedRange(range)
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: source,
                                             selection: fixture.editor.selectedRange())
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success("提案"))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: source)
        let delegate = EditProbeDelegate()
        fixture.editor.delegate = delegate
        defer { fixture.editor.delegate = nil }

        #expect(throws: AssistNativeReview.ApplyError.editorUnavailable) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
        #expect(delegate.calls == 0)
        #expect(fixture.session.tabs.selectedID == fixture.documentID)
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.editor.undoManager?.canUndo == false)
        #expect(fixture.session.tabs.recoveryDrafts.isEmpty)
        #expect(fixture.flow.review == nil)
    }

    @Test func theSyntheticPathNeverEnqueuesPersistentRecovery() async throws {
        let recovery = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { _ in Issue.record("A synthetic review must not make a recovery checkpoint.") },
            candidates: { [] }, discardConfirmed: { _ in }
        ))
        let fixture = try Fixture(source: "原稿", recovery: recovery)
        defer { fixture.window.contentView = nil }
        let source = fixture.editor.string
        let range = NSRange(location: 0, length: source.utf16.count)
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: source, selection: range)
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success("提案"))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: source)

        #expect(throws: AssistNativeReview.ApplyError.editorUnavailable) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
        #expect(fixture.editor.string == source)
        #expect(fixture.session.tabs.recoveryDrafts.isEmpty)
        #expect(fixture.flow.review == nil)
    }

    @Test func aMissingFirstPublicationReconcilesOnlyTheNativeEditAndPreservesUndoRedo() async throws {
        let prefix = "冒頭 か\u{3099}\r\n"
        let original = "古い本文"
        let suffix = "\r\n末尾 👩‍💻"
        let source = prefix + original + suffix
        let candidate = "新稿"
        let expected = prefix + candidate + suffix
        let fixture = try Fixture(source: source)
        defer {
            fixture.commits.dropNext = nil
            fixture.window.contentView = nil
        }
        let baseline = try #require(fixture.session.tabs.selectedTab?.document.revision)
        let undo = try #require(fixture.editor.undoManager)
        let selection = NSRange(location: prefix.utf16.count, length: original.utf16.count)
        fixture.editor.setSelectedRange(selection)
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: fixture.editor.string,
                                             selection: fixture.editor.selectedRange())
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success(candidate))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: fixture.editor.string)
        fixture.editor.setSelectedRange(NSRange(location: 1, length: 0))
        var selectionAfterNativeEdit: NSRange?
        fixture.commits.dropNext = { published in
            #expect(published.utf8.elementsEqual(expected.utf8))
            #expect(fixture.session.tabs.selectedTab?.document.revision == baseline)
            #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
            selectionAfterNativeEdit = fixture.editor.selectedRange()
        }

        let receipt = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                                     origin: .syntheticFixture)
        #expect(receipt.confirmation == .reconciledFromEditor)
        #expect(receipt.reviewID == review.id)
        #expect(receipt.documentID == fixture.documentID)
        #expect(receipt.selection == selection)
        #expect(receipt.before.utf8.elementsEqual(original.utf8))
        #expect(receipt.after.utf8.elementsEqual(candidate.utf8))
        #expect(receipt.appliedRevision == baseline + 1)
        #expect(fixture.session.tabs.selectedTab?.document.revision == baseline + 1)
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(fixture.session.tabs.recoveryDraft(for: fixture.documentID)?.source.utf8.elementsEqual(expected.utf8) == true)
        let nativeSelection = try #require(selectionAfterNativeEdit)
        #expect(fixture.editor.selectedRange() == nativeSelection)
        #expect(fixture.commits.callbackCount == 1)
        #expect(fixture.flow.review == nil)
        #expect(fixture.editor.undoManager === undo)

        try #require(undo.canUndo)
        undo.undo()
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(fixture.session.tabs.selectedTab?.document.revision == baseline + 2)
        #expect(fixture.commits.callbackCount == 2)
        #expect(undo.canUndo == false)
        try #require(undo.canRedo)
        undo.redo()
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(fixture.session.tabs.selectedTab?.document.revision == baseline + 3)
        #expect(fixture.commits.callbackCount == 3)
        #expect(undo.canRedo == false)
    }

    enum CommitAmbiguity: CaseIterable, Sendable {
        case mismatchedModel, advancedRevision, alteredNative, lostFocus, confirmedThenLostFocus
    }

    @Test(arguments: CommitAmbiguity.allCases)
    func anAmbiguousNativeCommitIsNotConfirmedOrRetried(_ ambiguity: CommitAmbiguity) async throws {
        let source = "原稿"
        let candidate = "か\u{3099}"
        let altered = "が" // Canonically equal to the proposal, but not byte-identical.
        let competingSource = "別の確定原文"
        let fixture = try Fixture(source: source)
        defer {
            fixture.commits.dropNext = nil
            fixture.window.contentView = nil
        }
        let selection = NSRange(location: 0, length: source.utf16.count)
        let request = try fixture.flow.begin(tabs: fixture.session.tabs, editorSource: source, selection: selection)
        let review = try await request.prepareReview(
            response: AssistGenerationResponse(requestID: request.id, result: .success(candidate))
        )
        try fixture.flow.present(review, tabs: fixture.session.tabs, editorSource: fixture.editor.string)
        fixture.commits.dropNext = { published in
            #expect(published.utf8.elementsEqual(candidate.utf8))
            #expect(fixture.editor.string.utf8.elementsEqual(candidate.utf8))
            switch ambiguity {
            case .mismatchedModel:
                fixture.session.applyCommittedSource(competingSource, to: fixture.documentID)
            case .advancedRevision:
                fixture.session.applyCommittedSource(competingSource, to: fixture.documentID)
                fixture.session.applyCommittedSource(source, to: fixture.documentID)
            case .alteredNative:
                fixture.editor.string = altered
            case .lostFocus, .confirmedThenLostFocus:
                if ambiguity == .confirmedThenLostFocus {
                    // A matching model revision cannot stand in for the post-edit focus check.
                    fixture.session.applyCommittedSource(published, to: fixture.documentID)
                }
                #expect(fixture.window.makeFirstResponder(nil))
                #expect(fixture.window.firstResponder !== fixture.editor)
            }
        }

        #expect(throws: AssistNativeReview.ApplyError.commitNotConfirmed) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
        #expect(fixture.flow.review == nil)
        let callbacksAfterRefusal = fixture.commits.callbackCount
        #expect(callbacksAfterRefusal > 0)
        #expect(throws: AssistProposalFlow.FlowError.inactive) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .syntheticFixture)
        }
        #expect(fixture.commits.callbackCount == callbacksAfterRefusal)
        #expect(fixture.session.tabs.selectedID == fixture.documentID)
        let expectedModel: (source: String, revision: UInt64) = switch ambiguity {
        case .mismatchedModel: (competingSource, 1)
        case .advancedRevision: (source, 2)
        case .alteredNative, .lostFocus: (source, 0)
        case .confirmedThenLostFocus: (candidate, 1)
        }
        let expectedNative = ambiguity == .alteredNative ? altered : candidate
        #expect(fixture.session.tabs.selectedTab?.document.revision == expectedModel.revision)
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(expectedModel.source.utf8) == true)
        #expect(fixture.editor.string.utf8.elementsEqual(expectedNative.utf8))
        if ambiguity == .lostFocus || ambiguity == .confirmedThenLostFocus {
            #expect(fixture.window.isKeyWindow)
            #expect(fixture.window.firstResponder !== fixture.editor)
        }
    }

    @Test func workspaceApprovalAndUndoCheckpointTheNativeCommits() async throws {
        let prefix = "冒頭 👩‍💻\r\n"
        let original = "古い本文"
        let suffix = "\r\n末尾"
        let source = prefix + original + suffix
        let candidate = "書き直したか\u{3099}"
        let expected = prefix + candidate + suffix
        let recorder = CheckpointRecorder()
        let recovery = recorder.makeQueue()
        let fixture = try Fixture(source: source, recovery: recovery)
        defer { fixture.window.contentView = nil }
        let undo = try #require(fixture.editor.undoManager)
        let selection = NSRange(location: prefix.utf16.count, length: original.utf16.count)
        let review = try await fixture.presentReplacement(candidate, in: selection)

        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes.isEmpty)
        #expect(fixture.commits.callbackCount == 0)
        #expect(fixture.session.tabs.selectedTab?.document.revision == 0)
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(undo.canUndo == false)

        let receipt = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                                     origin: .workspace, expectedEditor: fixture.editor)
        #expect(receipt.origin == .workspace)
        #expect(receipt.confirmation == .nativeCallback)
        #expect(receipt.documentID == fixture.documentID)
        #expect(receipt.appliedRevision == 1)
        #expect(fixture.commits.callbackCount == 1)
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(fixture.session.tabs.selectedTab?.document.revision == 1)
        #expect(fixture.flow.review == nil)

        let liveDraft = try #require(fixture.session.tabs.recoveryDraft(for: fixture.documentID))
        let applied = RecoveryDraft(id: liveDraft.id, revision: 1, source: expected)
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes == [applied])
        #expect(recovery.hasCheckpointed(applied))

        try #require(fixture.editor.undoManager === undo && undo.canUndo)
        undo.undo()
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(fixture.session.tabs.selectedTab?.document.revision == 2)
        #expect(fixture.commits.callbackCount == 2)
        #expect(undo.canUndo == false)
        #expect(undo.canRedo)
        let undone = RecoveryDraft(id: liveDraft.id, revision: 2, source: source)
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes == [applied, undone])
        #expect(recovery.hasCheckpointed(undone))
    }

    @Test(.timeLimit(.minutes(1)))
    func undoingAReviewedReplacementKeepsRecoveryUntilExplicitFirstSave() async throws {
        let files = FileManager.default
        let resolvedTempPath = Darwin.realpath(files.temporaryDirectory.path, nil)
        let tempPath = try #require(resolvedTempPath)
        defer { free(tempPath) }
        let directory = URL(filePath: String(cString: tempPath), directoryHint: .isDirectory)
            .appending(path: "hazakura-assist-first-save-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer {
            let resolved = directory.resolvingSymlinksInPath()
            if resolved.path == directory.path { try? files.removeItem(at: resolved) }
        }
        let destination = directory.appending(path: "synthetic.md")
        let store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
        let recovery = RecoveryCheckpointQueue(store: store)
        let unrelated = RecoveryDraft(id: UUID(), revision: 1, source: "別の合成原稿\n")
        try await store.checkpoint(unrelated)
        func orderedDrafts(_ drafts: [RecoveryDraft]) -> [RecoveryDraft] {
            drafts.sorted { $0.id.uuidString < $1.id.uuidString }
        }

        let prefix = "# 冒頭 👩‍💻 か\u{3099}\r\n"
        let original = "古い本文\n続き"
        let suffix = "\r\n末尾\r"
        let source = prefix + original + suffix
        let originalBytes = Data(source.utf8)
        let candidate = "書き直した本文"
        let expected = prefix + candidate + suffix
        let fixture = try Fixture(source: source, recovery: recovery)
        defer { fixture.window.contentView = nil }
        let session = fixture.session
        let untitled = try #require(session.tabs.selectedTab)
        let undo = try #require(fixture.editor.undoManager)
        try #require(untitled.originalSaveBaseline == nil && untitled.isDirty == false && undo.canUndo == false)
        let selection = NSRange(location: prefix.utf16.count, length: original.utf16.count)
        let review = try await fixture.presentReplacement(candidate, in: selection)
        // Moving the caret after review must not retarget approval's pinned range.
        fixture.editor.setSelectedRange(NSRange(location: 0, length: 0))

        // The candidate is synthetic; approval uses the recovery-enabled workspace path.
        let receipt = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: session,
                                                     origin: .workspace, expectedEditor: fixture.editor)
        await recovery.waitForCurrentWorker()
        #expect(receipt.confirmation == .nativeCallback)
        #expect(receipt.documentID == untitled.id && receipt.selection == selection)
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(session.firstSaveRequest == nil && session.saveCopyRequest == nil)
        #expect(try files.contentsOfDirectory(atPath: directory.path) == ["recovery"])
        let draftID = try #require(session.tabs.recoveryDraft(for: untitled.id)?.id)
        let adopted = RecoveryDraft(id: draftID, revision: untitled.document.revision + 1, source: expected)
        #expect(orderedDrafts(try await store.drafts()) == orderedDrafts([unrelated, adopted]))

        try #require(fixture.editor.undoManager === undo && undo.canUndo)
        undo.undo()
        await recovery.waitForCurrentWorker()
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(undo.canUndo == false && undo.canRedo)
        #expect(session.tabs.selectedTab?.isDirty == true, "Matching the initial bytes is not an implicit save.")
        let undone = RecoveryDraft(id: draftID, revision: adopted.revision + 1, source: source)
        let protectedDrafts = orderedDrafts([unrelated, undone])
        #expect(session.tabs.recoveryDraft(for: untitled.id) == undone)
        #expect(orderedDrafts(try await store.drafts()) == protectedDrafts)
        #expect(session.firstSaveRequest == nil)
        #expect(files.fileExists(atPath: destination.path) == false)

        session.requestDocumentSave()
        let request = try #require(session.firstSaveRequest)
        #expect(request.attempt.documentID == untitled.id)
        #expect(request.attempt.encoding == .utf8 && request.attempt.draft == undone)
        let access = SelectedOpenAccess(url: destination, needsStop: false)
        await session.writeRequestedFirstSave(request.id, to: access) { attempt, url in
            #expect(orderedDrafts(try await store.drafts()) == protectedDrafts)
            let saveReceipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
            #expect(orderedDrafts(try await store.drafts()) == protectedDrafts, "Keep recovery until the save receipt is accepted.")
            return saveReceipt
        }

        #expect(try Data(contentsOf: destination) == originalBytes)
        let saved = try #require(session.tabs.selectedTab)
        #expect(saved.id == untitled.id && saved.document.revision == undone.revision)
        let baseline = try #require(saved.originalSaveBaseline)
        #expect(baseline.name == destination.lastPathComponent && baseline.format.encoding == .utf8)
        #expect(baseline.originalBytes == originalBytes)
        #expect(saved.isDirty == false)
        #expect(session.tabs.recoveryDraft(for: untitled.id) == nil)
        #expect(try await store.drafts() == [unrelated])
    }

    @Test func workspaceApprovalOverTheParagraphLimitDoesNotChangeTheDraft() async throws {
        let source = "!" + String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - 1)
        let recorder = CheckpointRecorder()
        let recovery = recorder.makeQueue()
        let fixture = try Fixture(source: source, recovery: recovery)
        defer { fixture.window.contentView = nil }
        let undo = try #require(fixture.editor.undoManager)
        let selection = NSRange(location: 0, length: 1)
        let review = try await fixture.presentReplacement("xx", in: selection)

        #expect(throws: AssistNativeReview.ApplyError.exceedsEditorLimit(.paragraphTooLong)) {
            try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                           origin: .workspace, expectedEditor: fixture.editor)
        }
        #expect(fixture.flow.review == nil)
        #expect(!fixture.session.hasUnconfirmedAssistEdit)
        #expect(!undo.canUndo)
        #expect(fixture.editor.selectedRange() == selection)
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.revision == 0)
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(fixture.commits.callbackCount == 0)
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes.isEmpty)
    }

    @Test func workspaceApprovalWithoutACommitCallbackDoesNotReconcileOrReplay() async throws {
        let source = "冒頭\r\n古い本文"
        let candidate = "新しいか\u{3099}"
        let expected = "冒頭\r\n" + candidate
        let recorder = CheckpointRecorder()
        let recovery = recorder.makeQueue()
        let fixture = try Fixture(source: source, recovery: recovery)
        defer {
            fixture.commits.dropNext = nil
            fixture.window.contentView = nil
        }
        let undo = try #require(fixture.editor.undoManager)
        let session = fixture.session
        session.newTab()
        let siblingID = try #require(session.tabs.selectedID)
        try #require(siblingID != fixture.documentID)
        session.selectTab(fixture.documentID)
        try #require(session.tabs.selectedID == fixture.documentID)
        let selection = NSRange(location: "冒頭\r\n".utf16.count, length: "古い本文".utf16.count)
        let review = try await fixture.presentReplacement(candidate, in: selection)
        fixture.commits.dropNext = { published in
            #expect(published.utf8.elementsEqual(expected.utf8))
        }

        #expect(throws: AssistNativeReview.ApplyError.commitNotConfirmed) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .workspace, expectedEditor: fixture.editor)
        }
        #expect(fixture.flow.review == nil)
        #expect(throws: AssistProposalFlow.FlowError.inactive) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .workspace, expectedEditor: fixture.editor)
        }
        #expect(fixture.commits.callbackCount == 1)
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(fixture.session.tabs.selectedTab?.document.revision == 0)
        #expect(session.tabs.recoveryDrafts.isEmpty)
        #expect(session.hasUnconfirmedAssistEdit)
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes.isEmpty)

        // A duplicate publication of the old model bytes is not proof that the native buffer recovered.
        session.applyCommittedSource(source, to: fixture.documentID)
        #expect(session.hasUnconfirmedAssistEdit)

        session.selectTab(siblingID)
        try #require(session.tabs.selectedID == siblingID)
        #expect(session.hasUnconfirmedAssistEdit)
        session.selectTab(fixture.documentID)
        try #require(session.tabs.selectedID == fixture.documentID)
        #expect(session.hasUnconfirmedAssistEdit)
        #expect(session.prepareTabClose() == nil)
        #expect(session.tabs.selectedID == fixture.documentID) // Clean tabs also return nil when actually closed.
        #expect(session.reserveExitDiscard() == nil)

        try #require(session.tabs.selectedID == fixture.documentID && fixture.editor.window === fixture.window)
        try #require(fixture.editor.undoManager === undo && undo.canUndo)
        undo.undo()
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.selectedTab?.document.revision == 0)
        #expect(session.hasUnconfirmedAssistEdit == false)
        #expect(fixture.commits.callbackCount == 2)
        #expect(undo.canUndo == false)
        #expect(undo.canRedo)
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes.isEmpty)
    }

    @Test func workspaceApprovalLosingFocusAfterTheCommitStaysProtectedUntilUndo() async throws {
        let source = "原稿 か\u{3099}\r\n"
        let candidate = "別の原稿"
        let recorder = CheckpointRecorder()
        let recovery = recorder.makeQueue()
        let fixture = try Fixture(source: source, recovery: recovery)
        defer { fixture.window.contentView = nil }
        let session = fixture.session
        let undo = try #require(fixture.editor.undoManager)
        let review = try await fixture.presentReplacement(
            candidate, in: NSRange(location: 0, length: source.utf16.count)
        )
        fixture.commits.dropNext = { published in
            // Deliver the normal commit, then invalidate the post-edit focus check.
            session.applyCommittedSource(published, to: fixture.documentID)
            #expect(session.hasUnconfirmedAssistEdit)
            #expect(session.prepareTabClose() == nil)
            #expect(session.reserveExitDiscard() == nil)
            #expect(fixture.window.makeFirstResponder(nil))
        }

        #expect(throws: AssistNativeReview.ApplyError.commitNotConfirmed) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: session,
                                               origin: .workspace, expectedEditor: fixture.editor)
        }
        #expect(fixture.window.firstResponder !== fixture.editor)
        #expect(fixture.flow.review == nil)
        #expect(fixture.commits.callbackCount == 1)
        #expect(fixture.editor.string.utf8.elementsEqual(candidate.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(candidate.utf8) == true)
        #expect(session.tabs.selectedTab?.document.revision == 1)
        #expect(session.hasUnconfirmedAssistEdit)
        #expect(session.prepareTabClose() == nil)
        #expect(session.reserveExitDiscard() == nil)

        let applied = try #require(session.tabs.recoveryDraft(for: fixture.documentID))
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes == [applied])

        try #require(fixture.window.makeFirstResponder(fixture.editor))
        try #require(fixture.window.firstResponder === fixture.editor)
        #expect(session.hasUnconfirmedAssistEdit)
        // Repeating the adopted bytes after refocus does not verify the refused transaction.
        session.applyCommittedSource(candidate, to: fixture.documentID)
        #expect(session.hasUnconfirmedAssistEdit)
        try #require(fixture.editor.undoManager === undo && undo.canUndo)
        undo.undo()
        #expect(fixture.commits.callbackCount == 2)
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.selectedTab?.document.revision == 2)
        #expect(session.hasUnconfirmedAssistEdit == false)
        let undone = RecoveryDraft(id: applied.id, revision: 2, source: source)
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes == [applied, undone])
    }

    @Test(arguments: [false, true])
    func workspaceApprovalRequiresRecoveryWithoutStartupFailure(_ hasRecovery: Bool) async throws {
        let source = "原稿"
        let recorder = CheckpointRecorder()
        let recovery = hasRecovery ? recorder.makeQueue() : nil
        let fixture = try Fixture(source: source, recovery: recovery, recoveryUnavailable: hasRecovery)
        defer { fixture.window.contentView = nil }
        let review = try await fixture.presentReplacement("候補", in: NSRange(location: 0, length: source.utf16.count))

        #expect(throws: AssistNativeReview.ApplyError.editorUnavailable) {
            _ = try AssistNativeReview.approve(reviewID: review.id, flow: fixture.flow, session: fixture.session,
                                               origin: .workspace, expectedEditor: fixture.editor)
        }
        #expect(fixture.flow.review == nil)
        #expect(fixture.editor.string.utf8.elementsEqual(source.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.revision == 0)
        #expect(fixture.commits.callbackCount == 0)
        #expect(fixture.editor.undoManager?.canUndo == false)
        await recovery?.waitForCurrentWorker()
        #expect(await recorder.writes.isEmpty)
    }

    private actor CheckpointRecorder {
        private(set) var writes: [RecoveryDraft] = []

        @MainActor func makeQueue() -> RecoveryCheckpointQueue {
            RecoveryCheckpointQueue(backend: .init(
                checkpoint: { await self.record($0) }, candidates: { [] }, discardConfirmed: { _ in }
            ))
        }

        private func record(_ draft: RecoveryDraft) { writes.append(draft) }
    }

    @MainActor
    private final class EditProbeDelegate: NSObject, NSTextViewDelegate {
        private(set) var calls = 0

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool {
            calls += 1
            return true
        }
    }

    @MainActor
    private final class CommitPublications {
        var dropNext: ((String) -> Void)?
        private(set) var callbackCount = 0
        private var intercepting = false

        func shouldPublish(_ source: String) -> Bool {
            callbackCount += 1
            // Fault injection may itself trigger a nested native callback; do not publish it either.
            guard !intercepting else { return false }
            guard let dropNext else { return true }
            self.dropNext = nil
            intercepting = true
            defer { intercepting = false }
            dropNext(source)
            return false
        }
    }

    @MainActor
    private struct Fixture {
        let session: WorkspaceSession
        let documentID: UUID
        let editor: NSTextView
        let window: OffscreenReviewWindow
        let commits: CommitPublications
        let flow = AssistProposalFlow()
        // The existing NSTextStorage observation is owned by the coordinator, not the test text view.
        private let coordinator: TextKitEditor.Coordinator

        func presentReplacement(_ candidate: String, in selection: NSRange) async throws -> AssistProposalFlow.Review {
            editor.setSelectedRange(selection)
            let request = try flow.begin(tabs: session.tabs, editorSource: editor.string, selection: editor.selectedRange())
            let review = try await request.prepareReview(
                response: AssistGenerationResponse(requestID: request.id, result: .success(candidate))
            )
            try flow.present(review, tabs: session.tabs, editorSource: editor.string)
            return review
        }

        init(source: String, recovery: RecoveryCheckpointQueue? = nil, recoveryUnavailable: Bool = false) throws {
            let session = WorkspaceSession(source: source, recovery: recovery, recoveryUnavailable: recoveryUnavailable)
            let id = try #require(session.tabs.selectedID)
            let commits = CommitPublications()
            let coordinator = TextKitEditor(initialText: source, documentID: id,
                                            canEdit: { session.canEditSource },
                                            onCompositionChange: { session.tabs.setComposing($0, in: id) }) { text in
                if commits.shouldPublish(text) { session.applyCommittedSource(text, to: id) }
            }.makeCoordinator()
            let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            let editor = try #require(scroll.documentView as? NSTextView)
            let window = OffscreenReviewWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                                               styleMask: [.titled], backing: .buffered, defer: true)
            window.contentView = scroll
            session.window = window
            try #require(window.firstResponder === editor)
            self.session = session
            self.documentID = id
            self.editor = editor
            self.window = window
            self.commits = commits
            self.coordinator = coordinator
        }
    }

    private final class OffscreenReviewWindow: NSWindow {
        var reportsKey = true
        override var isKeyWindow: Bool { reportsKey }
    }
}
