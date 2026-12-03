import AppKit
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Observation
import Synchronization
import Testing

@MainActor
struct WorkspaceReadingPositionTests {
    private let source = "# 最初\n\n本文\n\n## 続き"

    @Test func liveTabsWithIdenticalTextAndRevisionKeepSeparatePositions() throws {
        let session = WorkspaceSession(source: "")
        let firstID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: firstID)
        let first = try openPreview(in: session)
        #expect(first.readingResume == .start)
        session.rememberMarkdownReadingPosition(1, previewID: first.id)
        session.dismissMarkdownPreview(first.id)

        session.newTab()
        let secondID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: secondID)
        let second = try openPreview(in: session)
        #expect(second.revision == first.revision)
        #expect(second.readingResume == .start)
        session.rememberMarkdownReadingPosition(2, previewID: second.id)
        session.dismissMarkdownPreview(second.id)

        let selectedFirst = session.tabs.select(firstID)
        try #require(selectedFirst)
        let reopenedFirst = try openPreview(in: session)
        #expect(reopenedFirst.readingResume == .sameRevision(1))
        session.dismissMarkdownPreview(reopenedFirst.id)
        let selectedSecond = session.tabs.select(secondID)
        try #require(selectedSecond)
        let reopenedSecond = try openPreview(in: session)
        #expect(reopenedSecond.readingResume == .sameRevision(2))
    }

    @Test func callbacksFromDismissedSheetCannotOverwritePosition() throws {
        let session = WorkspaceSession(source: source)
        let closed = try openPreview(in: session)
        session.rememberMarkdownReadingPosition(1, previewID: closed.id)
        session.dismissMarkdownPreview(closed.id)
        session.rememberMarkdownReadingPosition(2, previewID: closed.id)

        let active = try openPreview(in: session)
        #expect(active.readingResume == .sameRevision(1))
        session.rememberMarkdownReadingPosition(0, previewID: closed.id)
        session.dismissMarkdownPreview(active.id)
        let reopened = try openPreview(in: session)
        #expect(reopened.readingResume == .sameRevision(1))
    }

    @Test func aLiveSheetCannotRecordWhileAnotherTabIsSelectedOrWhileComposing() throws {
        let session = WorkspaceSession(source: source)
        let firstID = try #require(session.tabs.selectedID)
        session.newTab()
        let secondID = try #require(session.tabs.selectedID)
        let selectedFirst = session.tabs.select(firstID)
        try #require(selectedFirst)
        let preview = try openPreview(in: session)
        session.rememberMarkdownReadingPosition(1, previewID: preview.id)

        // These model native state changes arriving while the sheet is still open.
        session.tabs.setComposing(true, in: firstID)
        session.rememberMarkdownReadingPosition(0, previewID: preview.id)
        session.tabs.setComposing(false, in: firstID)
        let selectedSecond = session.tabs.select(secondID)
        try #require(selectedSecond)
        session.rememberMarkdownReadingPosition(2, previewID: preview.id)
        session.dismissMarkdownPreview(preview.id)
        let second = try openPreview(in: session)
        #expect(second.readingResume == .start)
        session.dismissMarkdownPreview(second.id)
        session.tabs.select(firstID)
        let first = try openPreview(in: session)
        #expect(first.readingResume == .sameRevision(1))
    }

    @Test func nativeMarkedTextCannotReplaceTheRememberedReadingPosition() throws {
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = NSTextView(frame: frame)
        editor.string = source
        window.contentView = editor
        try #require(window.makeFirstResponder(editor))
        session.window = window

        let preview = try openPreview(in: session)
        session.rememberMarkdownReadingPosition(1, previewID: preview.id)
        editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText() && !session.tabs.isComposing)
        let markedRange = editor.markedRange()
        let selection = editor.selectedRange()
        session.rememberMarkdownReadingPosition(2, previewID: preview.id)
        #expect(editor.markedRange() == markedRange)
        #expect(editor.selectedRange() == selection)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect(session.tabs.recoveryDrafts.isEmpty)
        session.dismissMarkdownPreview(preview.id)
        editor.unmarkText()

        let reopened = try openPreview(in: session)
        #expect(reopened.readingResume == .sameRevision(1))
        session.rememberMarkdownReadingPosition(2, previewID: reopened.id)
        session.dismissMarkdownPreview(reopened.id)
        #expect(try openPreview(in: session).readingResume == .sameRevision(2))
    }

    @Test(arguments: [false, true])
    func changedRevisionRejectsLateWritesAndDoesNotReuseAnUnanchoredPosition(undoToIdenticalText: Bool) throws {
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        let preview = try openPreview(in: session)
        session.rememberMarkdownReadingPosition(1, previewID: preview.id)
        session.applyCommittedSource(source + "\n\n追記", to: id)
        if undoToIdenticalText { session.applyCommittedSource(source, to: id) }

        session.rememberMarkdownReadingPosition(2, previewID: preview.id)
        session.dismissMarkdownPreview(preview.id)
        let reopened = try openPreview(in: session)
        #expect(reopened.revision > preview.revision)
        #expect((reopened.source == preview.source) == undoToIdenticalText)
        #expect(reopened.readingResume == .changedRevision(nil))
    }

    @Test(arguments: [-1, 2_000, Int.max])
    func invalidIndicesCannotOverwriteAValidPosition(invalid: Int) throws {
        let session = WorkspaceSession(source: source)
        let preview = try openPreview(in: session)
        session.rememberMarkdownReadingPosition(0, previewID: preview.id)
        session.rememberMarkdownReadingPosition(invalid, previewID: preview.id)
        session.dismissMarkdownPreview(preview.id)
        let reopened = try openPreview(in: session)
        #expect(reopened.readingResume == .sameRevision(0))
    }

    @Test func recordingDoesNotInvalidateObserversEditSourceOrCheckpoint() async throws {
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { _ in Issue.record("Reading must not checkpoint.") },
            candidates: { [] },
            discardConfirmed: { _ in Issue.record("Reading must not discard recovery.") }
        ))
        let session = WorkspaceSession(source: source, recovery: queue)
        let preview = try openPreview(in: session)
        let invalidated = Mutex(false)
        withObservationTracking {
            _ = session.markdownPreview
            _ = session.tabs
        } onChange: {
            invalidated.withLock { $0 = true }
        }

        session.rememberMarkdownReadingPosition(1, previewID: preview.id)
        session.rememberMarkdownReadingPosition(2, previewID: preview.id)
        #expect(invalidated.withLock { $0 } == false)
        #expect(session.markdownPreview?.id == preview.id)
        #expect(session.markdownPreview?.readingResume == MarkdownReadingResume.start)
        #expect(session.tabs.selectedTab?.document.source == source)
        #expect(session.tabs.selectedTab?.document.revision == 0)
        #expect(session.tabs.recoveryDrafts.isEmpty)
        await queue.waitForCurrentWorker()

        session.dismissMarkdownPreview(preview.id)
        let reopened = try openPreview(in: session)
        #expect(reopened.readingResume == .sameRevision(2))
        session.dismissMarkdownPreview(reopened.id)
        let close = session.tabs.requestCloseSelected()
        #expect(close == .closed)
    }

    @Test func aClosedTabRecreatedWithTheSameSourceAndRevisionStartsWithoutPosition() async throws {
        let session = WorkspaceSession(source: "")
        let firstID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: firstID)
        let first = try openPreview(in: session)
        session.rememberMarkdownReadingPosition(2, previewID: first.id)
        session.dismissMarkdownPreview(first.id)
        let request = try #require(session.prepareTabClose())
        let discard = try #require(session.resolveTabDiscard(request, discard: true))
        await discard.value
        try #require(session.tabs.tabs.isEmpty)

        session.newTab()
        let secondID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: secondID)
        let second = try openPreview(in: session)
        #expect(secondID != firstID)
        #expect(second.revision == first.revision)
        #expect(second.source == first.source)
        #expect(second.readingResume == .start)
    }

    @Test func repeatedRecoveryCreatesAnIndependentTabWithoutPosition() throws {
        let draft = RecoveryDraft(id: UUID(), revision: 7, source: source)
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { _ in }, candidates: { [draft] }, discardConfirmed: { _ in }
        ))
        let session = WorkspaceSession(source: "", recovery: queue)
        session.requestRecovery()
        let firstRestore = session.restore(draft)
        try #require(firstRestore == .restored)
        session.showsRecovery = false
        let before = session.tabs.recoveryDrafts
        let first = try openPreview(in: session)
        session.rememberMarkdownReadingPosition(2, previewID: first.id)
        session.dismissMarkdownPreview(first.id)
        #expect(session.tabs.recoveryDrafts == before)

        session.requestRecovery()
        let secondRestore = session.restore(draft)
        try #require(secondRestore == .restored)
        session.showsRecovery = false
        let second = try openPreview(in: session)
        #expect(second.documentID != first.documentID)
        #expect(second.revision == first.revision)
        #expect(second.readingResume == .start)
    }

    private func openPreview(in session: WorkspaceSession) throws -> WorkspaceSession.MarkdownPreviewSnapshot {
        session.requestMarkdownPreview()
        return try #require(session.markdownPreview)
    }
}
