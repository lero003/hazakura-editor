import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspacePaneImageTests {
    @Test func theSelectedRasterBelongsToOneOccurrenceOfTheExactLeaf() async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let revision = workspace.revision
            let result = try await MarkdownPreview.renderForWorkspacePreview(Workspace.draftSource)
            guard case .rendered(let blocks) = result else {
                Issue.record("Expected the workspace image projection.")
                return
            }
            let occurrences = blocks.indices.filter { blocks[$0].runs.first?.siblingImage != nil }
            try #require(occurrences.count == 2)
            let x = occurrences[0]
            let y = occurrences[1]
            let leaf = try #require(blocks[x].runs.first?.siblingImage)
            try #require(blocks[y].runs.first?.siblingImage == leaf)
            let differentName = try #require(URL(string: "./other.png"))
            let differentLeaf = try #require(LocalMarkdownImageReference.parse(differentName))

            #expect(session.canOfferWorkspaceImage(for: workspace.beforeEditing) == false)
            session.requestWorkspaceImage(leaf, blockIndex: x, for: workspace.beforeEditing)
            #expect(session.imagePreviewRequest == nil)
            #expect(session.workspaceImage(for: revision, blockIndex: x, leaf: leaf) == nil)
            #expect(session.workspaceImage(for: revision, blockIndex: y, leaf: leaf) == nil)

            for (selected, other) in [(x, y), (y, x)] {
                let request = try workspace.request(blockIndex: selected)
                weak var imageGrant: SelectedOpenAccess?
                var reads: [URL] = []
                await session.openImagePreview(request, select: {
                    #expect(session.imagePreviewReadingID == nil)
                    let access = SelectedOpenAccess(url: workspace.image, needsStop: false)
                    imageGrant = access
                    return access
                }, read: { url in
                    reads.append(url)
                    #expect(imageGrant != nil && session.imagePreviewReadingID == request)
                    return try await LocalImagePreview.read(from: url)
                })

                #expect(reads == [workspace.image])
                #expect(imageGrant == nil, "The raster must not retain the picker grant.")
                let image = try #require(session.workspaceImage(for: revision, blockIndex: selected, leaf: leaf))
                #expect(image.width == 3 && image.height == 2)
                #expect(session.workspaceImage(for: revision, blockIndex: other, leaf: leaf) == nil)
                #expect(session.workspaceImage(for: revision, blockIndex: selected, leaf: differentLeaf) == nil)
                #expect(session.imagePreviewNotice == nil)
                workspace.expectPickerFinished()
            }
            session.discardWorkspaceImage()
            #expect(session.workspaceImage(for: revision, blockIndex: y, leaf: leaf) == nil)
        }
    }

    enum PickerSelection: CaseIterable, Sendable { case cancelled, wrongName, wrongParent }

    @Test(arguments: PickerSelection.allCases)
    func cancelledOrMismatchedSelectionsNeverStartTheImageRead(_ selection: PickerSelection) async throws {
        try await withWorkspace { workspace in
            let request = try workspace.request()
            let session = workspace.session
            await session.openImagePreview(request, select: {
                switch selection {
                case .cancelled: return nil
                case .wrongName: return SelectedOpenAccess(url: workspace.wrongName, needsStop: false)
                case .wrongParent: return SelectedOpenAccess(url: workspace.wrongParent, needsStop: false)
                }
            }, read: { _ in
                Issue.record("Only the explicitly selected matching sibling may be read.")
                throw CancellationError()
            })

            workspace.expectPickerFinished()
            #expect(session.workspaceImage(for: workspace.revision, blockIndex: 1, leaf: workspace.leaf) == nil)
            #expect((session.imagePreviewNotice == nil) == (selection == .cancelled))
        }
    }

    enum ObsoleteStage: CaseIterable, Sendable { case picker, decodedRaster }

    @Test(arguments: ObsoleteStage.allCases)
    func narrowingAndReopeningDuringWorkCannotPublishTheObsoleteRaster(_ stage: ObsoleteStage) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let request = try workspace.request()
            @MainActor func reopenPane() {
                session.workspacePreviewLayoutChanged(width: 600)
                #expect(session.markdownPreviewRevision == nil)
                session.workspacePreviewLayoutChanged(width: 900)
                #expect(session.imagePreviewRequest == nil)
                #expect(session.isBusy, "The outstanding operation must keep its slot until it returns.")
            }

            var reads: [URL] = []
            await session.openImagePreview(request, select: {
                if stage == .picker { reopenPane() }
                return SelectedOpenAccess(url: workspace.image, needsStop: false)
            }, read: { url in
                reads.append(url)
                let image = try await LocalImagePreview.read(from: url)
                if stage == .decodedRaster { reopenPane() }
                return image
            })

            #expect(reads == (stage == .decodedRaster ? [workspace.image] : []))
            workspace.expectPickerFinished()
            let fresh = try #require(session.markdownPreviewRevision)
            #expect(fresh != workspace.revision)
            #expect(session.workspaceImage(for: workspace.revision, blockIndex: 1, leaf: workspace.leaf) == nil)
            #expect(session.workspaceImage(for: fresh, blockIndex: 1, leaf: workspace.leaf) == nil)
            #expect(session.imagePreviewNotice == nil)
            session.requestWorkspaceImage(workspace.leaf, blockIndex: 1, for: workspace.revision)
            #expect(session.imagePreviewRequest == nil)
            #expect(session.canOfferWorkspaceImage(for: fresh))
        }
    }

    enum PaneChange: CaseIterable, Sendable { case resize, switchTab }

    @Test(arguments: PaneChange.allCases)
    func returningToTheManuscriptDoesNotRestoreADiscardedRaster(_ change: PaneChange) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let request = try workspace.request()
            await session.openImagePreview(request, select: {
                SelectedOpenAccess(url: workspace.image, needsStop: false)
            })
            try #require(session.workspaceImage(for: workspace.revision, blockIndex: 1, leaf: workspace.leaf) != nil)

            switch change {
            case .resize:
                session.workspacePreviewLayoutChanged(width: 600)
                #expect(session.workspaceImage(for: workspace.revision, blockIndex: 1, leaf: workspace.leaf) == nil)
                session.workspacePreviewLayoutChanged(width: 900)
            case .switchTab:
                session.selectTab(workspace.scratchID)
                let scratchRevision = try #require(session.markdownPreviewRevision)
                try #require(scratchRevision.documentID == workspace.scratchID)
                #expect(session.canOfferWorkspaceImage(for: scratchRevision) == false)
                session.requestWorkspaceImage(workspace.leaf, blockIndex: 1, for: scratchRevision)
                #expect(session.imagePreviewRequest == nil)
                #expect(session.workspaceImage(for: workspace.revision, blockIndex: 1, leaf: workspace.leaf) == nil)
                session.selectTab(workspace.revision.documentID)
            }

            let current = try #require(session.markdownPreviewRevision)
            #expect(session.canOfferWorkspaceImage(for: current))
            #expect(session.workspaceImage(for: current, blockIndex: 1, leaf: workspace.leaf) == nil)
            workspace.expectPickerFinished()
        }
    }

    private func withWorkspace(_ test: (Workspace) async throws -> Void) async throws {
        // The real readers reject ancestor symlinks, including the system /var alias.
        let canonicalPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonicalPath)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-pane-image-\(UUID())", directoryHint: .isDirectory)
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
        try await workspace.expectDraftAndFilesPreserved()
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
        let image: URL
        let wrongName: URL
        let wrongParent: URL
        let png: Data
        let store: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue
        let session: WorkspaceSession
        let scratchID: UUID
        let beforeEditing: WorkspaceSession.MarkdownPreviewRevision
        let revision: WorkspaceSession.MarkdownPreviewRevision
        let leaf: LocalMarkdownImageReference.Leaf
        let drafts: [RecoveryDraft]
        let checkpoints: [RecoveryDraft]

        init(directory: URL, window: NSWindow) async throws {
            let otherFolder = directory.appending(path: "elsewhere", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: false)
            manuscript = directory.appending(path: "draft.md")
            image = directory.appending(path: "図 #%.png")
            wrongName = directory.appending(path: "other.png")
            wrongParent = otherFolder.appending(path: "図 #%.png")
            // The same synthetic static 3×2 RGBA PNG used by the image-preview tests.
            png = try #require(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAEUlEQVR4nGPYYhPVAMMMyBwAjSAKvXTpaNwAAAAASUVORK5CYII="
            ))
            try Data(Self.originalSource.utf8).write(to: manuscript, options: .withoutOverwriting)
            for url in [image, wrongName, wrongParent] { try png.write(to: url, options: .withoutOverwriting) }
            let destination = try #require(URL(string: "./%E5%9B%B3%20%23%25.png"))
            leaf = try #require(LocalMarkdownImageReference.parse(destination))

            store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            queue = RecoveryCheckpointQueue(store: store)
            session = WorkspaceSession(source: "別の合成原稿", recovery: queue)
            session.window = window
            scratchID = try #require(session.tabs.selectedID)
            session.requestOpenForEditing()
            let request = try #require(session.openRequest)
            let manuscriptURL = manuscript
            await session.openSelectedFileForEditing(request, choose: { _ in
                SelectedOpenAccess(url: manuscriptURL, needsStop: false)
            })
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.originalSaveBaseline != nil && tab.isReadOnly == false)
            session.workspacePreviewLayoutChanged(width: 900)
            beforeEditing = try #require(session.markdownPreviewRevision)
            session.applyCommittedSource(Self.draftSource, to: tab.id)
            revision = try #require(session.markdownPreviewRevision)
            try #require(session.tabs.selectedTab?.isDirty == true)
            drafts = session.tabs.recoveryDrafts
            await queue.waitForCurrentWorker()
            checkpoints = try await store.drafts()
            try #require(drafts.count == 1 && checkpoints == drafts)
        }

        func request(blockIndex: Int = 1, sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
            try #require(session.canOfferWorkspaceImage(for: revision), sourceLocation: sourceLocation)
            session.requestWorkspaceImage(leaf, blockIndex: blockIndex, for: revision)
            let request = try #require(session.imagePreviewRequest, sourceLocation: sourceLocation)
            try #require(request.isWorkspaceImage, sourceLocation: sourceLocation)
            return request.id
        }

        func expectPickerFinished(sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(session.imagePreviewRequest == nil && session.imagePreviewReadingID == nil,
                    sourceLocation: sourceLocation)
            #expect(session.imagePreviewReport == nil && session.isBusy == false, sourceLocation: sourceLocation)
        }

        func expectDraftAndFilesPreserved() async throws {
            #expect(session.tabs.selectedID == revision.documentID && session.tabs.tabs.map(\.id) == [scratchID, revision.documentID])
            #expect(session.tabs.selectedTab?.document.revision == revision.revision)
            #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == Data(Self.draftSource.utf8))
            #expect(session.tabs.selectedTab?.isDirty == true && session.tabs.recoveryDrafts == drafts)
            await queue.waitForCurrentWorker()
            #expect(try await store.drafts() == checkpoints)
            #expect(try Data(contentsOf: manuscript) == Data(Self.originalSource.utf8))
            for url in [image, wrongName, wrongParent] { #expect(try Data(contentsOf: url) == png) }
        }
    }
}
