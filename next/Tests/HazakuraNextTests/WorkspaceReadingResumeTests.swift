import Testing
@testable import HazakuraNext
import HazakuraNextCore

@MainActor
struct WorkspaceReadingResumeTests {
    private let source = "# 序章\n\n本文\n\n## 続き\n\n末尾"
    private let headingIndex = 2

    @Test func relocatesAfterTwoEditsOnlyInTheSameLiveTab() async throws {
        let session = WorkspaceSession(source: "")
        let originalID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: originalID)
        let original = try openPreview(in: session)
        let anchor = try await captureHeading(in: original)
        session.rememberMarkdownReadingPosition(headingIndex, previewID: original.id, anchor: anchor)
        session.dismissMarkdownPreview(original.id)

        let firstEdit = "新しい導入\n\n" + source
        let secondEdit = "# 前書き\n\n" + firstEdit
        session.applyCommittedSource(firstEdit, to: originalID)
        session.applyCommittedSource(secondEdit, to: originalID)
        let reopened = try openPreview(in: session)
        let editedBlocks = try await render(reopened.source)
        #expect(reopened.documentID == originalID)
        #expect(reopened.revision == original.revision + 2)
        #expect(reopened.readingResume == .changedRevision(anchor))
        #expect(reopened.readingResume.resolve(in: editedBlocks) == .block(4))
        session.dismissMarkdownPreview(reopened.id)

        session.newTab()
        let siblingID = try #require(session.tabs.selectedID)
        try #require(siblingID != originalID)
        for revisionSource in [source, firstEdit, secondEdit] {
            session.applyCommittedSource(revisionSource, to: siblingID)
        }
        let sibling = try openPreview(in: session)
        try #require(sibling.source == reopened.source && sibling.revision == reopened.revision)
        #expect(sibling.readingResume == .start)
        #expect(sibling.readingResume.resolve(in: editedBlocks) == .start)
    }

    @Test(arguments: ["## 続き\n\n## 続き", "## 別章"])
    func duplicateOrDeletedHeadingCannotResumeEvenWhenTheOldIndexStillExists(replacement: String) async throws {
        let session = WorkspaceSession(source: source)
        let original = try openPreview(in: session)
        let anchor = try await captureHeading(in: original)
        session.rememberMarkdownReadingPosition(headingIndex, previewID: original.id, anchor: anchor)
        session.dismissMarkdownPreview(original.id)

        let edited = "# 序章\n\n本文\n\n\(replacement)\n\n末尾"
        session.applyCommittedSource(edited, to: original.documentID)
        let reopened = try openPreview(in: session)
        let editedBlocks = try await render(reopened.source)
        try #require(editedBlocks.indices.contains(headingIndex))
        #expect(reopened.readingResume == .changedRevision(anchor))
        #expect(reopened.readingResume.resolve(in: editedBlocks) == .unavailable)
    }

    @Test func callbackFromStillOpenOlderRevisionCannotReplaceTheRetainedAnchor() async throws {
        let session = WorkspaceSession(source: source)
        let original = try openPreview(in: session)
        let blocks = try await render(original.source)
        let retained = try #require(MarkdownReadingAnchor.capture(blockIndex: headingIndex, in: blocks))
        let stale = try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: blocks))
        session.rememberMarkdownReadingPosition(headingIndex, previewID: original.id, anchor: retained)

        session.applyCommittedSource("新しい導入\n\n" + source, to: original.documentID)
        try #require(session.markdownPreview?.id == original.id)
        session.rememberMarkdownReadingPosition(0, previewID: original.id, anchor: stale)
        session.dismissMarkdownPreview(original.id)

        let reopened = try openPreview(in: session)
        let editedBlocks = try await render(reopened.source)
        #expect(reopened.readingResume == .changedRevision(retained))
        #expect(reopened.readingResume.resolve(in: editedBlocks) == .block(3))
    }

    @Test func recapturingAParagraphRetainsItsIndexButClearsThePreviousAnchor() async throws {
        let session = WorkspaceSession(source: source)
        let original = try openPreview(in: session)
        let blocks = try await render(original.source)
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: headingIndex, in: blocks))
        let paragraphIndex = try #require(blocks.firstIndex { $0.kind == .paragraph })
        let paragraphAnchor = MarkdownReadingAnchor.capture(blockIndex: paragraphIndex, in: blocks)
        try #require(paragraphAnchor == nil)
        session.rememberMarkdownReadingPosition(headingIndex, previewID: original.id, anchor: anchor)
        session.rememberMarkdownReadingPosition(paragraphIndex, previewID: original.id, anchor: paragraphAnchor)
        session.dismissMarkdownPreview(original.id)

        let sameRevision = try openPreview(in: session)
        #expect(sameRevision.readingResume == .sameRevision(paragraphIndex))
        #expect(sameRevision.readingResume.resolve(in: blocks) == .block(paragraphIndex))
        session.dismissMarkdownPreview(sameRevision.id)

        session.applyCommittedSource("新しい導入\n\n" + source, to: original.documentID)
        let changedRevision = try openPreview(in: session)
        let editedBlocks = try await render(changedRevision.source)
        #expect(changedRevision.readingResume == .changedRevision(nil))
        #expect(changedRevision.readingResume.resolve(in: editedBlocks) == .unavailable)
    }

    private func openPreview(in session: WorkspaceSession) throws -> WorkspaceSession.MarkdownPreviewSnapshot {
        session.requestMarkdownPreview()
        return try #require(session.markdownPreview)
    }

    private func captureHeading(in preview: WorkspaceSession.MarkdownPreviewSnapshot) async throws -> MarkdownReadingAnchor {
        let blocks = try await render(preview.source)
        return try #require(MarkdownReadingAnchor.capture(blockIndex: headingIndex, in: blocks))
    }

    private func render(_ source: String) async throws -> [MarkdownPreview.Block] {
        switch try await MarkdownPreview.render(source, includesReadingAnchors: true) {
        case .rendered(let blocks): return blocks
        case .unavailable(let reason): throw RenderUnavailable(reason: reason)
        }
    }

    private struct RenderUnavailable: Error {
        let reason: MarkdownPreview.Limit
    }
}
