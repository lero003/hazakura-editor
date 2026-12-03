import AppKit
import CoreGraphics
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceFigureHTMLExportTests {
    @Test func figureExportRequiresAnAlreadyDisplayedRaster() async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            try #require(session.canExport)
            #expect(session.hasWorkspaceFigureForExport(for: workspace.revision) == false)
            #expect(session.canExportWorkspaceFigure(for: workspace.revision) == false)

            session.requestWorkspaceFigureExport(.html, for: workspace.revision)

            #expect(session.exportRequest == nil && session.exportPickerID == nil)
            #expect(session.imagePreviewRequest == nil)
            try await workspace.expectPreserved()
        }
    }

    @Test(arguments: [false, true])
    func onlyExplicitExportPublishesTheExactHeldRaster(_ replaceImageOnDisk: Bool) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let raster = try await workspace.installRaster()
            var ordinary = WorkspaceSession.ExportOperations()
            ordinary.renderHTMLIncludingFigure = { _, _, _, _ in
                Issue.record("Ordinary HTML export cannot use a raster from the preview pane.")
                throw CancellationError()
            }
            session.requestExport(.html)
            let ordinaryID = try #require(session.exportPickerID)
            try #require(session.exportDestinationRequest(ordinaryID)?.id == ordinaryID)
            await session.writeRequestedExport(ordinaryID, to: workspace.ordinaryOutput, using: ordinary)
            #expect(session.completedExport?.id == ordinaryID)
            let plain = try String(contentsOf: workspace.ordinaryOutput, encoding: .utf8)
            #expect(plain.contains("<img ") == false && plain.contains("data:image/") == false)
            #expect(plain.contains("別の図版") && plain.contains("選んだ図版"))
            try #require(workspace.currentRaster === raster)

            // The selected file no longer decodes. Export must still work from the held object alone.
            let replacement = Data("External replacement, not a PNG".utf8)
            if replaceImageOnDisk { try replacement.write(to: workspace.imageURL, options: .atomic) }
            let blockIndex = workspace.blockIndex
            let leaf = workspace.leaf
            let sourceBytes = Data(Workspace.draftSource.utf8)
            var explicit = WorkspaceSession.ExportOperations()
            explicit.renderHTML = { _ in
                Issue.record("Explicit figure export cannot silently fall back to ordinary HTML.")
                throw CancellationError()
            }
            explicit.renderHTMLIncludingFigure = { source, index, reference, image in
                #expect(Data(source.utf8) == sourceBytes)
                #expect(index == blockIndex && reference == leaf)
                #expect(image === raster, "The renderer must receive the same decoded object shown in the pane.")
                return try await MarkdownHTMLExport.renderIncludingFigure(
                    source: source, blockIndex: index, leaf: reference, image: image
                )
            }
            let explicitID = try workspace.requestFigureExport()
            try #require(session.exportDestinationRequest(explicitID)?.id == explicitID)
            await session.writeRequestedExport(explicitID, to: workspace.figureOutput, using: explicit)

            #expect(session.completedExport?.id == explicitID)
            let html = try String(contentsOf: workspace.figureOutput, encoding: .utf8)
            #expect(html.components(separatedBy: "<img ").count == 2)
            #expect(html.contains("src=\"data:image/png;base64,") && html.contains("alt=\"選んだ図版\""))
            #expect(html.contains("別の図版") && html.contains("alt=\"別の図版\"") == false)
            #expect(html.contains("img-src data:") && html.contains("図 #%.png") == false)
            #expect(html.contains("%E5%9B%B3%20%23%25.png") == false)
            #expect(try String(contentsOf: workspace.ordinaryOutput, encoding: .utf8) == plain)
            try await workspace.expectPreserved(imageBytes: replaceImageOnDisk ? replacement : workspace.png)
        }
    }

    enum ExportGate: CaseIterable, Sendable { case beforePicker, afterPicker, afterRender }
    enum Invalidation: CaseIterable, Sendable { case discardedRaster, reopenedPane, sourceRevision, windowAttachment }

    @Test(arguments: ExportGate.allCases, Invalidation.allCases)
    func staleFigureCannotPassAnyExportGate(_ gate: ExportGate, _ change: Invalidation) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let raster = try await workspace.installRaster()
            let id = try workspace.requestFigureExport()
            defer { session.cancelExport(id) } // The view releases its picker request even when preflight fails.

            if gate == .beforePicker {
                workspace.invalidate(change)
                #expect(session.exportDestinationRequest(id) == nil)
                session.cancelExport(id)
            } else {
                try #require(session.exportDestinationRequest(id)?.id == id)
                var operations = rejectingPublication()
                operations.renderHTMLIncludingFigure = { _, _, _, image in
                    try #require(gate == .afterRender, "A stale picker result must not reach the renderer.")
                    #expect(image === raster)
                    // The renderer has captured the raster and can still return useful bytes.
                    await workspace.invalidate(change)
                    return "<!doctype html><p>Stale figure output</p>"
                }
                if gate == .afterPicker { workspace.invalidate(change) }
                await session.writeRequestedExport(id, to: workspace.figureOutput, using: operations)
            }

            #expect(workspace.currentRaster == nil)
            #expect(session.hasWorkspaceFigureForExport(for: workspace.revision) == false)
            #expect(session.exportRequest == nil && session.completedExport == nil)
            #expect(FileManager.default.fileExists(atPath: workspace.figureOutput.path) == false)
            try await workspace.expectPreserved(sourceWasEdited: change == .sourceRevision)
        }
    }

    @Test(arguments: [false, true])
    func cancelledFigureExportLeavesNoDestination(_ duringRender: Bool) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let raster = try await workspace.installRaster()
            let id = try workspace.requestFigureExport()
            try #require(session.exportDestinationRequest(id)?.id == id)
            if duringRender {
                await confirmation { called in
                    var operations = rejectingPublication()
                    operations.renderHTMLIncludingFigure = { _, _, _, image in
                        called()
                        #expect(image === raster)
                        await session.cancelExportRendering(id)
                        #expect(Task.isCancelled)
                        return "<!doctype html><p>Cancelled figure output</p>"
                    }
                    await session.writeRequestedExport(id, to: workspace.figureOutput, using: operations)
                }
            } else {
                session.cancelExport(id)
            }
            #expect(session.exportRequest == nil && session.completedExport == nil && session.isBusy == false)
            #expect(FileManager.default.fileExists(atPath: workspace.figureOutput.path) == false)
            try await workspace.expectPreserved()
        }
    }

    @Test(arguments: [false, true])
    func onlyExplicitPDFExportUsesTheHeldFigure(invalidateDuringRendering: Bool) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let raster = try await workspace.installRaster()
            try #require(session.canExportWorkspaceFigure(for: workspace.revision))

            let plain = Data("synthetic plain renderer".utf8)
            let withFigure = Data("synthetic figure renderer".utf8)
            let output = workspace.figureOutput.deletingLastPathComponent().appending(path: "figure.pdf")
            var operations = WorkspaceSession.ExportOperations()
            operations.renderPDF = { _ in plain }
            operations.renderPDFIncludingFigure = { source, block, leaf, image in
                #expect(Data(source.utf8) == Data(Workspace.draftSource.utf8))
                #expect(block == workspace.blockIndex && leaf == workspace.leaf && image === raster)
                if invalidateDuringRendering { workspace.invalidate(.reopenedPane) }
                return withFigure
            }
            // Only the workspace routing is under test here; PDF pixels are covered in the WebKit suite.
            operations.writePDF = { data, url in try data.write(to: url, options: .withoutOverwriting) }
            session.requestExport(.pdf)
            let ordinaryID = try #require(session.exportPickerID)
            await session.writeRequestedExport(ordinaryID, to: output, using: operations)
            #expect(try Data(contentsOf: output) == plain)
            let figureOutput = output.deletingLastPathComponent().appending(path: "with-figure.pdf")
            session.requestWorkspaceFigureExport(.pdf, for: workspace.revision)
            let id = try #require(session.exportPickerID)
            try #require(session.exportDestinationRequest(id)?.id == id)
            await session.writeRequestedExport(id, to: figureOutput, using: operations)
            if invalidateDuringRendering {
                #expect(!FileManager.default.fileExists(atPath: figureOutput.path))
            } else {
                #expect(try Data(contentsOf: figureOutput) == withFigure)
                #expect(session.completedExport?.id == id)
            }
            #expect(session.exportRequest == nil)
            #expect(try Data(contentsOf: output) == plain)
            try await workspace.expectPreserved()
        }
    }

    enum EPUBTiming: CaseIterable, Sendable { case current, beforeMetadata, afterMetadata, afterRender }

    @Test(arguments: EPUBTiming.allCases)
    func epubBodyFigureStaysSeparateFromMetadataAndIsRechecked(_ timing: EPUBTiming) async throws {
        try await withWorkspace { workspace in
            let session = workspace.session
            let raster = try await workspace.installRaster()
            let output = workspace.figureOutput.deletingLastPathComponent().appending(path: "body-figure.epub")
            session.requestWorkspaceFigureExport(.epub, for: workspace.revision)
            let id = try #require(session.epubMetadataRequestID)
            #expect(session.exportPickerID == nil)
            if timing == .beforeMetadata {
                workspace.invalidate(.reopenedPane)
                #expect(!session.confirmEPUBMetadata(id, metadata: .standard))
                #expect(session.exportRequest == nil)
                #expect(!FileManager.default.fileExists(atPath: output.path))
                try await workspace.expectPreserved()
                return
            }
            let confirmed = session.confirmEPUBMetadata(id, metadata: .standard)
            try #require(confirmed)
            if timing == .afterMetadata {
                workspace.invalidate(.reopenedPane)
                session.startPickingExportDestination(id)
                #expect(session.exportRequest == nil)
                #expect(!FileManager.default.fileExists(atPath: output.path))
                try await workspace.expectPreserved()
                return
            }
            session.startPickingExportDestination(id)
            try #require(session.exportDestinationRequest(id)?.id == id)
            let index = workspace.blockIndex
            let reference = workspace.leaf
            let sourceBytes = Data(Workspace.draftSource.utf8)
            let exported = Data("synthetic EPUB output".utf8)
            var operations = WorkspaceSession.ExportOperations()
            operations.renderEPUB = { _, _, _ in
                Issue.record("The dedicated EPUB action must not silently omit the figure.")
                throw CancellationError()
            }
            operations.renderEPUBIncludingFigure = { source, _, cover, block, leaf, image in
                #expect(Data(source.utf8) == sourceBytes)
                #expect(cover == nil && block == index && leaf == reference && image === raster)
                if timing == .afterRender { await workspace.invalidate(.reopenedPane) }
                return exported
            }
            operations.writeEPUB = { data, url in try data.write(to: url, options: .withoutOverwriting) }
            await session.writeRequestedExport(id, to: output, using: operations)
            #expect(session.exportRequest == nil)
            if timing == .current {
                #expect(try Data(contentsOf: output) == exported)
                #expect(session.completedExport?.id == id)
            } else {
                #expect(!FileManager.default.fileExists(atPath: output.path))
            }
            try await workspace.expectPreserved()
        }
    }

    private func rejectingPublication() -> WorkspaceSession.ExportOperations {
        .init(renderHTML: { _ in
            Issue.record("A stale or cancelled figure must not fall back to ordinary HTML.")
            throw CancellationError()
        }, writeHTML: { _, _ in
            Issue.record("A stale or cancelled figure must not reach the publisher.")
            throw CancellationError()
        })
    }

    private func withWorkspace(_ test: @MainActor (Workspace) async throws -> Void) async throws {
        let canonicalPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonicalPath)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-figure-html-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            let checked = directory.resolvingSymlinksInPath()
            if checked.path == directory.path { try? FileManager.default.removeItem(at: checked) }
        }
        let workspace = try await Workspace(directory: directory)
        try await test(workspace)
    }

    private final class PaneWindow: NSWindow {
        override var isVisible: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    @MainActor
    private final class Workspace {
        static let originalSource = "# 合成原稿\n\n![別の図版](./%E5%9B%B3%20%23%25.png)\n\n![選んだ図版](./%E5%9B%B3%20%23%25.png)\n"
        static let draftSource = originalSource + "\n下書き e\u{0301} 🌸\r\n"
        static let newSource = draftSource + "\n後の確定編集\n"

        let manuscript: URL
        let imageURL: URL
        let png: Data
        let ordinaryOutput: URL
        let figureOutput: URL
        let window: PaneWindow
        let store: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue
        let session: WorkspaceSession
        let revision: WorkspaceSession.MarkdownPreviewRevision
        let blockIndex: Int
        let leaf: LocalMarkdownImageReference.Leaf
        let tabIDs: [UUID]
        let drafts: [RecoveryDraft]

        init(directory: URL) async throws {
            let manuscript = directory.appending(path: "source.md")
            self.manuscript = manuscript
            imageURL = directory.appending(path: "図 #%.png")
            ordinaryOutput = directory.appending(path: "ordinary.html")
            figureOutput = directory.appending(path: "figure.html")
            png = try #require(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAEUlEQVR4nGPYYhPVAMMMyBwAjSAKvXTpaNwAAAAASUVORK5CYII="
            ))
            try Data(Self.originalSource.utf8).write(to: manuscript, options: .withoutOverwriting)
            try png.write(to: imageURL, options: .withoutOverwriting)
            let result = try await MarkdownPreview.renderForWorkspacePreview(Self.draftSource)
            let projected: [MarkdownPreview.Block]? = if case .rendered(let blocks) = result { blocks } else { nil }
            let blocks = try #require(projected)
            let occurrences = blocks.indices.filter { blocks[$0].runs.first?.siblingImage != nil }
            try #require(occurrences.count == 2)
            blockIndex = occurrences[1]
            leaf = try #require(blocks[occurrences[1]].runs.first?.siblingImage)

            let store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            self.store = store
            let queue = RecoveryCheckpointQueue(store: store)
            self.queue = queue
            let session = WorkspaceSession(source: "別の合成原稿", recovery: queue)
            self.session = session
            let window = PaneWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400),
                                    styleMask: [.titled], backing: .buffered, defer: true)
            self.window = window
            session.window = window
            session.requestOpenForEditing()
            let request = try #require(session.openRequest)
            await session.openSelectedFileForEditing(request) { _ in SelectedOpenAccess(url: manuscript, needsStop: false) }
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.originalSaveBaseline != nil && tab.isReadOnly == false)
            session.workspacePreviewLayoutChanged(width: 900)
            session.applyCommittedSource(Self.draftSource, to: tab.id)
            revision = try #require(session.markdownPreviewRevision)
            tabIDs = session.tabs.tabs.map(\.id)
            drafts = session.tabs.recoveryDrafts
            try #require(drafts.count == 1)
            await queue.waitForCurrentWorker()
            try #require(try await store.drafts() == drafts)
        }

        var currentRaster: CGImage? { session.workspaceImage(for: revision, blockIndex: blockIndex, leaf: leaf) }

        func installRaster(sourceLocation: SourceLocation = #_sourceLocation) async throws -> CGImage {
            session.requestWorkspaceImage(leaf, blockIndex: blockIndex, for: revision)
            let request = try #require(session.imagePreviewRequest, sourceLocation: sourceLocation)
            try #require(request.isWorkspaceImage, sourceLocation: sourceLocation)
            await session.openImagePreview(request.id, select: {
                SelectedOpenAccess(url: imageURL, needsStop: false)
            })
            return try #require(currentRaster, sourceLocation: sourceLocation)
        }

        func requestFigureExport(sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
            try #require(session.hasWorkspaceFigureForExport(for: revision), sourceLocation: sourceLocation)
            try #require(session.canExportWorkspaceFigure(for: revision), sourceLocation: sourceLocation)
            session.requestWorkspaceFigureExport(.html, for: revision)
            let request = try #require(session.exportRequest, sourceLocation: sourceLocation)
            try #require(request.format == .html && session.exportPickerID == request.id, sourceLocation: sourceLocation)
            return request.id
        }

        func invalidate(_ change: Invalidation) {
            switch change {
            case .discardedRaster:
                // Unlike the other cases, the window, pane and source are all still current.
                session.discardWorkspaceImage()
                #expect(session.markdownPreviewRevision == revision)
            case .reopenedPane:
                session.workspacePreviewLayoutChanged(width: 600)
                session.workspacePreviewLayoutChanged(width: 900)
                #expect(session.markdownPreviewRevision != nil && session.markdownPreviewRevision != revision)
            case .sourceRevision:
                session.applyCommittedSource(Self.newSource, to: revision.documentID)
            case .windowAttachment:
                // Even returning to the very same owner must not revive the discarded raster.
                session.window = nil
                session.window = window
            }
        }

        func expectPreserved(sourceWasEdited: Bool = false, imageBytes: Data? = nil) async throws {
            let expectedSource = sourceWasEdited ? Self.newSource : Self.draftSource
            let expectedRevision = revision.revision + (sourceWasEdited ? 1 : 0)
            let selected = try #require(session.tabs.selectedTab)
            #expect(selected.id == revision.documentID && session.tabs.tabs.map(\.id) == tabIDs)
            #expect(selected.isDirty && selected.document.revision == expectedRevision)
            #expect(Data(selected.document.source.utf8) == Data(expectedSource.utf8))
            let expectedDrafts = sourceWasEdited
                ? [try #require(session.tabs.recoveryDraft(for: revision.documentID))] : drafts
            #expect(session.tabs.recoveryDrafts == expectedDrafts)
            await queue.waitForCurrentWorker()
            #expect(try await store.drafts() == expectedDrafts)
            #expect(try Data(contentsOf: manuscript) == Data(Self.originalSource.utf8))
            #expect(try Data(contentsOf: imageURL) == (imageBytes ?? png))
        }
    }
}
