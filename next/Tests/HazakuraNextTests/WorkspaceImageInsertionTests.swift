import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceImageInsertionTests {
    @Test(arguments: [false, true])
    func insertionCommitsOneRecoverableNativeEditBeforeAnExplicitSave(replacesSelection: Bool) async throws {
        let files = try Files()
        defer { files.remove() }
        let editor = try await files.openEditor()
        defer { editor.detach() }
        let session = editor.session
        if !replacesSelection {
            editor.view.setSelectedRange(NSRange(location: Files.selection.location, length: 0))
        }
        let request = try editor.requestInsertion()
        await session.openImagePreview(request, select: { SelectedOpenAccess(url: files.image, needsStop: false) })

        let reference = "![](./%E5%9B%B3%20%23%25.png)"
        let inserted = Files.prefix + reference + (replacesSelection ? "" : Files.selectedText) + Files.suffix
        let insertedBytes = Data(inserted.utf8)
        #expect(Data(editor.view.string.utf8) == insertedBytes)
        #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == insertedBytes)
        #expect(session.tabs.selectedID == editor.id)
        #expect(session.tabs.selectedTab?.document.revision == editor.initialRevision + 1)
        #expect(session.tabs.selectedTab?.isDirty == true)
        editor.expectOperationFinished()
        #expect(session.imagePreviewNotice == nil)
        let draft = try #require(session.tabs.recoveryDraft(for: editor.id))
        await files.queue.waitForCurrentWorker()
        let checkpoint = try #require(try await files.store.drafts().first)
        #expect(checkpoint == draft)
        #expect(Data(checkpoint.source.utf8) == insertedBytes)
        #expect(try Data(contentsOf: files.manuscript) == Files.originalBytes)
        #expect(try Data(contentsOf: files.image) == files.png)

        try #require(editor.undo.canUndo)
        editor.undo.undo()
        #expect(Data(editor.view.string.utf8) == Files.originalBytes)
        #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == Files.originalBytes)
        #expect(editor.undo.canUndo == false)
        try #require(editor.undo.canRedo)
        editor.undo.redo()
        #expect(Data(editor.view.string.utf8) == insertedBytes)
        #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == insertedBytes)
        #expect(editor.undo.canRedo == false)

        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: files.manuscript) == insertedBytes)
        #expect(try Data(contentsOf: files.image) == files.png)
        #expect(session.tabs.selectedTab?.isDirty == false)
        #expect(try await files.store.drafts().isEmpty)
    }

    @Test func showingTheInsertedFigureReusesOnlyItsCurrentRasterUntilTheRevisionChanges() async throws {
        let reference = "![](./%E5%9B%B3%20%23%25.png)"
        let prefix = "# 合成原稿\n\n\(reference)\n\n"
        let placeholder = "図版を挿入"
        let original = prefix + placeholder + "\n"
        let selection = NSRange(location: prefix.utf16.count, length: placeholder.utf16.count)
        let files = try Files()
        defer { files.remove() }
        let editor = try await files.openEditor(originalBytes: Data(original.utf8), selection: selection)
        defer { editor.detach() }
        let session = editor.session
        session.workspacePreviewLayoutChanged(width: 900)

        let insertion = try editor.requestInsertion()
        var decoded: LocalImagePreview?
        await session.openImagePreview(insertion, select: { SelectedOpenAccess(url: files.image, needsStop: false) }, read: { url in
            let preview = try await LocalImagePreview.read(from: url)
            decoded = preview
            return preview
        })
        await files.queue.waitForCurrentWorker()
        let raster = try #require(decoded).image
        let revision = try #require(session.markdownPreviewRevision)
        let source = try #require(session.tabs.selectedTab?.document.source)
        try #require(source == prefix + reference + "\n")
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
            Issue.record("Expected the inserted reference in the workspace preview.")
            return
        }
        let occurrences = blocks.indices.filter { blocks[$0].runs.first?.siblingImage != nil }
        try #require(occurrences.count == 2)
        let earlier = occurrences[0]
        let inserted = occurrences[1]
        let leaf = try #require(blocks[inserted].runs.first?.siblingImage)
        try #require(blocks[earlier].runs.first?.siblingImage == leaf)
        try #require(session.canOfferWorkspaceImage(for: revision))
        #expect(session.workspaceImage(for: revision, blockIndex: inserted, leaf: leaf) == nil)

        session.requestWorkspaceImage(leaf, blockIndex: inserted, for: revision)
        #expect(session.imagePreviewRequest == nil)
        let shown = try #require(session.workspaceImage(for: revision, blockIndex: inserted, leaf: leaf))
        #expect(shown === raster)
        #expect(session.workspaceImage(for: revision, blockIndex: earlier, leaf: leaf) == nil)

        try #require(editor.undo.canUndo)
        editor.undo.undo()
        #expect(editor.view.string == original)
        #expect(session.workspaceImage(for: revision, blockIndex: inserted, leaf: leaf) == nil)
        try #require(editor.undo.canRedo)
        editor.undo.redo()
        await files.queue.waitForCurrentWorker()
        let fresh = try #require(session.markdownPreviewRevision)
        try #require(fresh != revision && session.tabs.selectedTab?.document.source == source)
        session.requestWorkspaceImage(leaf, blockIndex: inserted, for: fresh)
        #expect(session.imagePreviewRequest?.isWorkspaceImage == true)
        #expect(session.workspaceImage(for: fresh, blockIndex: inserted, leaf: leaf) == nil)
    }

    enum PickerResult: CaseIterable, Sendable { case siblingFolder, cancelled, movedSelection }

    @Test(arguments: PickerResult.allCases)
    func rejectedOrCancelledSelectionNeverReadsTheImage(_ result: PickerResult) async throws {
        let files = try Files()
        defer { files.remove() }
        let editor = try await files.openEditor()
        defer { editor.detach() }
        let request = try editor.requestInsertion()

        await editor.session.openImagePreview(request, select: {
            switch result {
            case .siblingFolder:
                return SelectedOpenAccess(url: files.siblingImage, needsStop: false)
            case .cancelled:
                return nil
            case .movedSelection:
                editor.view.setSelectedRange(Files.movedSelection)
                return SelectedOpenAccess(url: files.image, needsStop: false)
            }
        }, read: { _ in
            Issue.record("An out-of-scope, cancelled, or stale selection must not start image I/O.")
            throw CancellationError()
        })

        editor.expectUnchanged(selection: result == .movedSelection ? Files.movedSelection : Files.selection)
        #expect((editor.session.imagePreviewNotice == nil) == (result == .cancelled))
        #expect(try Data(contentsOf: files.siblingImage) == files.png)
    }

    enum LateChange: CaseIterable, Sendable { case movedSelection, lostKey, hidden, dismissed }

    @Test(arguments: LateChange.allCases)
    func validatedImageCannotEditAfterTheOriginalTargetStopsBeingCurrent(_ change: LateChange) async throws {
        let files = try Files()
        defer { files.remove() }
        let editor = try await files.openEditor()
        defer { editor.detach() }
        let request = try editor.requestInsertion()
        var validatedImage = false
        await editor.session.openImagePreview(request, select: {
            SelectedOpenAccess(url: files.image, needsStop: false)
        }, read: { url in
            let image = try await LocalImagePreview.read(from: url)
            validatedImage = true
            #expect(editor.session.imagePreviewReadingID == request)
            // Change the synthetic editor/window while the read is still outstanding to the session.
            switch change {
            case .movedSelection: editor.view.setSelectedRange(Files.movedSelection)
            case .lostKey: editor.window.reportsKey = false
            case .hidden: editor.window.reportsVisible = false
            case .dismissed: editor.session.dismissImagePreview(request)
            }
            return image
        })

        #expect(validatedImage, "The late-change case must reach image validation.")
        editor.expectUnchanged(selection: change == .movedSelection ? Files.movedSelection : Files.selection)
        #expect((editor.session.imagePreviewNotice == nil) == (change == .dismissed))
        #expect(try Data(contentsOf: files.manuscript) == Files.originalBytes)
        #expect(try Data(contentsOf: files.image) == files.png)
    }

    private final class SyntheticWindow: NSWindow {
        var reportsKey = true
        var reportsVisible = true
        override var isKeyWindow: Bool { reportsKey }
        override var isVisible: Bool { reportsVisible }
    }

    @MainActor
    private struct Editor {
        let session: WorkspaceSession
        let window: SyntheticWindow
        let view: NSTextView
        let id: UUID
        let initialRevision: UInt64
        let undo: UndoManager
        private let coordinator: TextKitEditor.Coordinator

        init(session: WorkspaceSession, window: SyntheticWindow, tab: ScratchTabs.Tab, selection: NSRange) throws {
            self.session = session
            self.window = window
            let id = tab.id
            self.id = id
            initialRevision = tab.document.revision
            let source = tab.document.source
            coordinator = TextKitEditor(initialText: source, documentID: id, canEdit: { session.canEditSource },
                                        onCompositionChange: { session.tabs.setComposing($0, in: id) }) { text in
                session.applyCommittedSource(text, to: id)
            }.makeCoordinator()
            let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            let view = try #require(scroll.documentView as? NSTextView)
            self.view = view
            undo = try #require(view.undoManager)
            window.contentView = scroll
            try #require(window.makeFirstResponder(view) && window.firstResponder === view)
            view.setSelectedRange(selection)
            try #require(view.selectedRange() == selection && undo.canUndo == false)
        }

        func detach() {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }

        func requestInsertion(sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
            try #require(session.canRequestImageInsertion, sourceLocation: sourceLocation)
            session.requestImageInsertion()
            let request = try #require(session.imagePreviewRequest, sourceLocation: sourceLocation)
            try #require(request.isInsertion, sourceLocation: sourceLocation)
            return request.id
        }

        func expectOperationFinished(sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(session.imagePreviewRequest == nil && session.imagePreviewReport == nil, sourceLocation: sourceLocation)
            #expect(session.imagePreviewReadingID == nil && session.isBusy == false, sourceLocation: sourceLocation)
        }

        func expectUnchanged(selection: NSRange, sourceLocation: SourceLocation = #_sourceLocation) {
            expectOperationFinished(sourceLocation: sourceLocation)
            #expect(view.selectedRange() == selection, sourceLocation: sourceLocation)
            #expect(Data(view.string.utf8) == Files.originalBytes, sourceLocation: sourceLocation)
            #expect(session.tabs.selectedID == id, sourceLocation: sourceLocation)
            #expect(session.tabs.selectedTab?.document.revision == initialRevision, sourceLocation: sourceLocation)
            #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == Files.originalBytes,
                    sourceLocation: sourceLocation)
            #expect(session.tabs.recoveryDraft(for: id) == nil && undo.canUndo == false, sourceLocation: sourceLocation)
        }
    }

    @MainActor
    private struct Files {
        static let prefix = "前🌸\r\n"
        static let selectedText = "e\u{0301}図"
        static let suffix = "\r\n後"
        static let originalBytes = Data((prefix + selectedText + suffix).utf8)
        static let selection = NSRange(location: prefix.utf16.count, length: selectedText.utf16.count)
        static let movedSelection = NSRange(location: 1, length: 0)

        let directory: URL
        let store: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue
        let png: Data
        var manuscript: URL { directory.appending(path: "manuscripts/draft.md") }
        var image: URL { directory.appending(path: "manuscripts/図 #%.png") }
        var siblingImage: URL { directory.appending(path: "elsewhere/図 #%.png") }

        init() throws {
            // The real readers reject symlink ancestors, including the system /var alias.
            let canonicalPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
            let path = try #require(canonicalPath)
            defer { free(path) }
            directory = URL(filePath: String(cString: path), directoryHint: .isDirectory)
                .appending(path: "hazakura-image-insertion-\(UUID())", directoryHint: .isDirectory)
            store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            queue = RecoveryCheckpointQueue(store: store)
            // Synthetic static 3×2 RGBA PNG.
            png = try #require(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAEUlEQVR4nGPYYhPVAMMMyBwAjSAKvXTpaNwAAAAASUVORK5CYII="
            ))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func openEditor(originalBytes: Data = Files.originalBytes, selection: NSRange = Files.selection) async throws -> Editor {
            for folder in [manuscript.deletingLastPathComponent(), siblingImage.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            try originalBytes.write(to: manuscript, options: .withoutOverwriting)
            try png.write(to: image, options: .withoutOverwriting)
            try png.write(to: siblingImage, options: .withoutOverwriting)
            let session = WorkspaceSession(source: "合成原稿", recovery: queue)
            let window = SyntheticWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                         styleMask: [.titled], backing: .buffered, defer: true)
            session.window = window
            session.requestOpenForEditing()
            let open = try #require(session.openRequest)
            await session.openSelectedFileForEditing(open, choose: { _ in
                SelectedOpenAccess(url: manuscript, needsStop: false)
            })
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.originalSaveBaseline != nil && tab.isReadOnly == false)
            try #require(session.canRequestImageInsertion == false, "No native editor is focused yet.")
            return try Editor(session: session, window: window, tab: tab, selection: selection)
        }

        func remove() {
            let resolved = directory.resolvingSymlinksInPath()
            if resolved.path == directory.path { try? FileManager.default.removeItem(at: resolved) }
        }
    }
}
