import AppKit
import CoreGraphics
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceReaderImageTests {
    @Test func paneReaderUsesOnlyTheExactHeldRasterAndOccurrence() async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let paneImage = try await workspace.installPaneRaster()
            let reader = try workspace.openPaneReader()
            #expect(reader.includesWorkspaceImage)
            #expect(reader.documentID == workspace.revision.documentID)
            #expect(reader.revision == workspace.revision.revision)
            #expect(reader.source.utf8.elementsEqual(Workspace.draftSource.utf8))

            #expect(session.workspaceImageIndexForMarkdownReader(reader.id) == workspace.blockIndex)
            #expect(session.workspaceImageIndexForMarkdownReader(UUID()) == nil)
            let shown = workspace.readerRaster(reader.id)
            #expect(shown === paneImage, "Reader must use the very same raster, not a second decode.")
            #expect(workspace.readerRaster(reader.id, blockIndex: workspace.otherOccurrence) == nil)
            #expect(workspace.readerRaster(reader.id, leaf: workspace.differentLeaf) == nil)
            #expect(workspace.readerRaster(UUID()) == nil)
            #expect(session.imagePreviewRequest == nil && session.imagePreviewReadingID == nil)
            try await workspace.expectDraftPreserved()
        }
    }

    @Test func paneReaderWithoutASelectionAndDirectReaderWithASelectionHaveNoAsset() async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let unselected = try workspace.openPaneReader()
            #expect(unselected.includesWorkspaceImage == false)
            #expect(workspace.readerRaster(unselected.id) == nil)
            #expect(session.workspaceImageIndexForMarkdownReader(unselected.id) == nil)
            session.dismissMarkdownPreview(unselected.id)

            let paneImage = try await workspace.installPaneRaster()
            session.requestMarkdownPreview()
            let direct = try #require(session.markdownPreview)
            let held = session.workspaceImage(for: workspace.revision, blockIndex: workspace.blockIndex, leaf: workspace.leaf)
            #expect(held === paneImage, "The direct Reader must not discard the right pane's raster either.")
            #expect(direct.includesWorkspaceImage == false)
            #expect(workspace.readerRaster(direct.id) == nil)
            #expect(session.workspaceImageIndexForMarkdownReader(direct.id) == nil)
            try await workspace.expectDraftPreserved()
        }
    }

    @Test func closedReaderIDsCannotReuseTheSameOrAReplacementRaster() async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let original = try await workspace.installPaneRaster()
            let first = try workspace.openPaneReader()
            let shownFirst = workspace.readerRaster(first.id)
            try #require(shownFirst === original)

            session.dismissMarkdownPreview(first.id)
            #expect(workspace.readerRaster(first.id) == nil)
            let reopened = try workspace.openPaneReader()
            #expect(reopened.id != first.id)
            #expect(reopened.includesWorkspaceImage)
            let shownAgain = workspace.readerRaster(reopened.id)
            #expect(shownAgain === original, "Closing Reader alone must not discard the pane's raster.")
            #expect(workspace.readerRaster(first.id) == nil)

            session.discardWorkspaceImage()
            #expect(workspace.readerRaster(reopened.id) == nil)
            #expect(session.workspaceImageIndexForMarkdownReader(reopened.id) == nil)
            session.dismissMarkdownPreview(reopened.id)
            // A new explicit selection of the same file, same revision, same block and same leaf.
            let replacement = try await workspace.installPaneRaster()
            try #require(replacement !== original)
            let latest = try workspace.openPaneReader()
            #expect(latest.includesWorkspaceImage)
            #expect(latest.id != reopened.id && latest.id != first.id)
            #expect(session.workspaceImageIndexForMarkdownReader(latest.id) == workspace.blockIndex)
            #expect(session.workspaceImageIndexForMarkdownReader(reopened.id) == nil)
            let shownReplacement = workspace.readerRaster(latest.id)
            #expect(shownReplacement === replacement)
            #expect(workspace.readerRaster(first.id) == nil)
            #expect(workspace.readerRaster(reopened.id) == nil)
            try await workspace.expectDraftPreserved()
        }
    }

    enum Invalidation: CaseIterable, Sendable { case paneHidden, committedEdit, windowDetach }

    @Test(arguments: Invalidation.allCases)
    func activeReaderLosesItsImageWhenThePaneContextIsInvalidated(_ change: Invalidation) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let paneImage = try await workspace.installPaneRaster()
            let reader = try workspace.openPaneReader()
            let shown = workspace.readerRaster(reader.id)
            try #require(shown === paneImage)

            switch change {
            case .paneHidden:
                session.workspacePreviewLayoutChanged(width: 600)
                try #require(session.markdownPreviewRevision == nil)
                #expect(workspace.readerRaster(reader.id) == nil)
                session.workspacePreviewLayoutChanged(width: 900)
                let reopened = try #require(session.markdownPreviewRevision)
                #expect(reopened != workspace.revision)
            case .committedEdit:
                // Keep the two occurrences intact; revision, not filename or position, must invalidate.
                let updated = Workspace.draftSource + "\n次の確定版\n"
                session.applyCommittedSource(updated, to: workspace.revision.documentID)
                let current = try #require(session.markdownPreviewRevision)
                #expect(current.revision != workspace.revision.revision)
                #expect(session.tabs.selectedTab?.document.source == updated)
                await workspace.queue.waitForCurrentWorker()
                #expect(try await workspace.store.drafts() == session.tabs.recoveryDrafts)
            case .windowDetach:
                session.window = nil
                #expect(session.window == nil)
            }

            #expect(workspace.readerRaster(reader.id) == nil)
            #expect(session.workspaceImageIndexForMarkdownReader(reader.id) == nil)
            if change != .committedEdit { try await workspace.expectDraftPreserved() }
        }
    }

    private func withWorkspace(_ test: @MainActor (Workspace) async throws -> Void) async throws {
        // The real readers reject ancestor symlinks, including macOS's /var alias.
        let canonicalPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonicalPath)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-reader-image-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            let checked = directory.resolvingSymlinksInPath()
            if checked.path == directory.path { try? FileManager.default.removeItem(at: checked) }
        }
        let window = PaneWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled],
                                backing: .buffered, defer: true)
        defer { withExtendedLifetime(window) {} }
        let workspace = try await Workspace(directory: directory, window: window)
        try await test(workspace)
        try workspace.expectFilesPreserved()
    }

    private final class PaneWindow: NSWindow {
        override var isVisible: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    @MainActor
    private struct Workspace {
        static let originalSource = "# 合成原稿\n\n![x](./%E5%9B%B3%20%23%25.png)\n\n![y](./%E5%9B%B3%20%23%25.png)\n"
        static let draftSource = originalSource + "\n下書き e\u{0301} 🌸\r\n"

        let manuscript: URL
        let imageURL: URL
        let png: Data
        let store: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue
        let session: WorkspaceSession
        let revision: WorkspaceSession.MarkdownPreviewRevision
        let blockIndex: Int
        let otherOccurrence: Int
        let leaf: LocalMarkdownImageReference.Leaf
        let differentLeaf: LocalMarkdownImageReference.Leaf
        let tabIDs: [UUID]
        let drafts: [RecoveryDraft]

        init(directory: URL, window: NSWindow) async throws {
            manuscript = directory.appending(path: "draft.md")
            imageURL = directory.appending(path: "図 #%.png")
            // Synthetic static 3×2 RGBA PNG used by WorkspacePaneImageTests.
            png = try #require(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAEUlEQVR4nGPYYhPVAMMMyBwAjSAKvXTpaNwAAAAASUVORK5CYII="
            ))
            try Data(Self.originalSource.utf8).write(to: manuscript, options: .withoutOverwriting)
            try png.write(to: imageURL, options: .withoutOverwriting)
            let result = try await MarkdownPreview.renderForWorkspacePreview(Self.draftSource)
            let projectedBlocks: [MarkdownPreview.Block]? = if case .rendered(let blocks) = result { blocks } else { nil }
            let blocks = try #require(projectedBlocks, "Expected the workspace image projection.")
            let occurrences = blocks.indices.filter { blocks[$0].runs.first?.siblingImage != nil }
            try #require(occurrences.count == 2)
            blockIndex = occurrences[0]
            otherOccurrence = occurrences[1]
            let selectedLeaf = try #require(blocks[occurrences[0]].runs.first?.siblingImage)
            try #require(blocks[occurrences[1]].runs.first?.siblingImage == selectedLeaf)
            leaf = selectedLeaf
            let other = try #require(URL(string: "./other.png"))
            differentLeaf = try #require(LocalMarkdownImageReference.parse(other))

            let recoveryStore = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            store = recoveryStore
            let recoveryQueue = RecoveryCheckpointQueue(store: recoveryStore)
            queue = recoveryQueue
            let workspaceSession = WorkspaceSession(source: "別の合成原稿", recovery: recoveryQueue)
            session = workspaceSession
            workspaceSession.window = window
            workspaceSession.requestOpenForEditing()
            let request = try #require(workspaceSession.openRequest)
            let manuscriptURL = manuscript
            await workspaceSession.openSelectedFileForEditing(request, choose: { _ in
                SelectedOpenAccess(url: manuscriptURL, needsStop: false)
            })
            let tab = try #require(workspaceSession.tabs.selectedTab)
            try #require(tab.originalSaveBaseline != nil && tab.isReadOnly == false)
            workspaceSession.workspacePreviewLayoutChanged(width: 900)
            workspaceSession.applyCommittedSource(Self.draftSource, to: tab.id)
            revision = try #require(workspaceSession.markdownPreviewRevision)
            tabIDs = workspaceSession.tabs.tabs.map(\.id)
            drafts = workspaceSession.tabs.recoveryDrafts
            try #require(workspaceSession.tabs.selectedTab?.isDirty == true && drafts.count == 1)
            await recoveryQueue.waitForCurrentWorker()
            try #require(try await recoveryStore.drafts() == drafts)
        }

        func installPaneRaster(sourceLocation: SourceLocation = #_sourceLocation) async throws -> CGImage {
            try #require(session.canOfferWorkspaceImage(for: revision), sourceLocation: sourceLocation)
            session.requestWorkspaceImage(leaf, blockIndex: blockIndex, for: revision)
            let request = try #require(session.imagePreviewRequest, sourceLocation: sourceLocation)
            try #require(request.isWorkspaceImage, sourceLocation: sourceLocation)
            weak var grant: SelectedOpenAccess?
            var selectedURLs: [URL] = []
            await session.openImagePreview(request.id, select: {
                let selected = SelectedOpenAccess(url: imageURL, needsStop: false)
                grant = selected
                return selected
            }, read: { url in
                selectedURLs.append(url)
                return try await LocalImagePreview.read(from: url)
            })
            #expect(selectedURLs == [imageURL], sourceLocation: sourceLocation)
            #expect(grant == nil, "The installed raster must not retain the picker grant.", sourceLocation: sourceLocation)
            let image = try #require(session.workspaceImage(for: revision, blockIndex: blockIndex, leaf: leaf),
                                     sourceLocation: sourceLocation)
            #expect(image.width == 3 && image.height == 2, sourceLocation: sourceLocation)
            return image
        }

        func openPaneReader(sourceLocation: SourceLocation = #_sourceLocation) throws -> WorkspaceSession.MarkdownPreviewSnapshot {
            session.requestMarkdownPreview(fromPane: revision)
            return try #require(session.markdownPreview, sourceLocation: sourceLocation)
        }

        func readerRaster(_ id: UUID, blockIndex: Int? = nil, leaf: LocalMarkdownImageReference.Leaf? = nil) -> CGImage? {
            session.workspaceImageForMarkdownReader(id, blockIndex: blockIndex ?? self.blockIndex, leaf: leaf ?? self.leaf)
        }

        func expectDraftPreserved() async throws {
            #expect(session.tabs.selectedID == revision.documentID && session.tabs.tabs.map(\.id) == tabIDs)
            #expect(session.tabs.selectedTab?.document.revision == revision.revision)
            #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == Data(Self.draftSource.utf8))
            #expect(session.tabs.selectedTab?.isDirty == true && session.tabs.recoveryDrafts == drafts)
            await queue.waitForCurrentWorker()
            #expect(try await store.drafts() == drafts)
        }

        func expectFilesPreserved() throws {
            #expect(try Data(contentsOf: manuscript) == Data(Self.originalSource.utf8))
            #expect(try Data(contentsOf: imageURL) == png)
        }
    }
}
