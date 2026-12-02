import AppKit
import Darwin
import Foundation
import HazakuraNextCore
@testable import HazakuraNext
import Testing

@MainActor
struct WorkspaceQuickOpenSessionTests {
    enum Choice: CaseIterable {
        case open, existingDraft, externalEditBeforeSearch, changedFile, cancel, hidePane, compositionStarts
        case openAfterSheetComposition, cancelAfterSheetComposition
    }

    @Test func quickOpenKeepsTheFirstGenerationShortcutWithoutACurrentWorkspace() throws {
        _ = NSApplication.shared
        let delegate = ScratchApplicationDelegate(source: "")
        let file = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        let item = try #require(file.item(withTitle: WorkspaceMenuLanguage.japanese.quickOpenTitle))
        #expect(item.keyEquivalent == "p" && item.keyEquivalentModifierMask == .command)
        #expect(delegate.validateMenuItem(item) == false)
    }

    enum ReadOnlyHit: CaseIterable { case name, contents, changedContents, sameContentsOtherFile, comparisonSnapshot }

    @Test(arguments: ReadOnlyHit.allCases)
    func workspaceSearchReusesOnlyUnchangedReadableTabs(_ scenario: ReadOnlyHit) async throws {
        _ = NSApplication.shared
        let resolved = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
            .appending(path: "hazakura-search-readonly-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "target.md")
        let source = "🌸\r\n\r\n桜のしおり"
        let updated = source + "\n外部で追記"
        try Data(source.utf8).write(to: target)
        let snapshotURL = scenario == .sameContentsOtherFile ? root.appending(path: "other.md") : target
        if snapshotURL != target { try Data(source.utf8).write(to: snapshotURL) }
        let snapshot = try await SelectedTextFile.read(from: snapshotURL)
        let session = WorkspaceSession(source: "空の原稿")
        let draftID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の原稿", to: draftID)
        let drafts = session.tabs.recoveryDrafts
        try #require(!drafts.isEmpty && !session.supportsEditableOriginals)
        let existing = try #require(scenario == .comparisonSnapshot
            ? session.tabs.openComparisonSnapshot(snapshot) : session.tabs.openReadOnly(snapshot))
        let shouldReuse = scenario == .name || scenario == .contents
        if shouldReuse {
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: target.path)
            let current = try await SelectedTextFile.read(from: target)
            try #require(current.version != snapshot.version && current.workspaceTabFingerprint == snapshot.workspaceTabFingerprint)
            for _ in 2..<ScratchTabs.limit { session.newTab() }
            try #require(session.tabs.tabs.count == ScratchTabs.limit)
        } else if scenario == .changedContents {
            try Data(updated.utf8).write(to: target)
        }
        session.selectTab(draftID)
        let count = session.tabs.tabs.count
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: true)
        defer { withExtendedLifetime(window) {} }
        session.window = window
        session.workspaceDocumentsLayoutChanged(width: 950)
        session.requestFolderCatalog(in: .sidebar)
        let folder = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(folder, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }

        if scenario == .contents { session.requestWorkspaceSourceSearch() } else { session.requestQuickOpen() }
        let request = try #require(session.quickOpenRequest)
        if scenario == .contents {
            let report = try #require(await session.searchWorkspaceSource(request.id, query: "桜のしおり"))
            let hit = try #require(report.result.hits.first)
            try #require(session.chooseWorkspaceSourceHit(request.id, reportID: report.id, hitID: hit.id))
        } else {
            await session.scanQuickOpen(request.id)
            let hit = try #require(session.quickOpenSnapshot?.matches("target.md").hits.first)
            try #require(session.chooseQuickOpenHit(request.id, hitID: hit.id))
        }
        session.quickOpenSheetDidClose()
        await session.openQuickOpenSelection(try #require(session.readyQuickOpenSelectionID))
        let selected = try #require(session.tabs.selectedTab)
        #expect((selected.id == existing) == shouldReuse)
        #expect(selected.isReadOnly && !selected.isComparisonSnapshot)
        #expect(session.tabs.tabs.count == count + (shouldReuse ? 0 : 1))
        #expect(session.tabs.tabs.first(where: { $0.id == existing })?.document.source == source)
        #expect(selected.document.source == (scenario == .changedContents ? updated : source))
        #expect(session.tabs.recoveryDrafts == drafts && session.fileNotice == nil)
        if scenario == .contents {
            let id = try #require(session.readySourceRevealID)
            #expect(session.takeSourceReveal(id, documentID: selected.id, editorSource: source) == NSRange(location: 6, length: 5))
        }
        #expect(try Data(contentsOf: target) == Data(selected.document.source.utf8))
    }

    @Test(arguments: Choice.allCases)
    func quickOpenActsOnlyOnTheApprovedWorkspaceHit(_ choice: Choice) async throws {
        _ = NSApplication.shared
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-quick-open-\(UUID())", directoryHint: .isDirectory)
        let child = root.appending(path: "章", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appending(path: "同名.md")
        let target = child.appending(path: "同名.md")
        try Data("別の本文".utf8).write(to: first)
        let originalBytes = Data("章の本文".utf8)
        try originalBytes.write(to: target)
        let store = DraftRecoveryStore(directory: root.appending(path: ".recovery"))
        let recovery = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "下書き", recovery: recovery)
        let frame = NSRect(x: 0, y: 0, width: 950, height: 560)
        let window = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let usesSheetComposition = choice == .openAfterSheetComposition || choice == .cancelAfterSheetComposition
        let sheet = usesSheetComposition
            ? NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true) : nil
        sheet?.isReleasedWhenClosed = false
        defer {
            window.simulatedSheet = nil
            sheet?.close()
        }
        session.window = window
        session.workspaceDocumentsLayoutChanged(width: 950)
        let draft = try #require(session.tabs.selectedID)
        #expect(session.canRequestQuickOpen == false)
        session.requestFolderCatalog(in: .sidebar)
        let folder = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(folder, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }

        var existingID: UUID?
        var baselineVersion: SelectedTextFile.Version?
        var expectedDiskBytes = originalBytes
        if choice == .existingDraft || choice == .externalEditBeforeSearch {
            session.requestOpenForEditing()
            let open = try #require(session.openRequest)
            await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(droppedURL: target) }
            let document = try #require(session.tabs.selectedID)
            existingID = document
            baselineVersion = try #require(session.tabs.selectedTab?.originalSaveBaseline?.version)
            session.applyCommittedSource("編集中の章", to: document)
            await recovery.waitForCurrentWorker()
            session.selectTab(draft)
        }
        if choice == .externalEditBeforeSearch {
            let addition = Data("\n外部で追記".utf8)
            let handle = try FileHandle(forWritingTo: target)
            try handle.seekToEnd()
            try handle.write(contentsOf: addition)
            try handle.close()
            expectedDiskBytes += addition
        }
        let staleID: UUID?
        if usesSheetComposition {
            session.requestQuickOpen()
            let previousID = try #require(session.quickOpenRequest?.id)
            session.cancelQuickOpen(previousID)
            try #require(session.quickOpenRequest == nil)
            staleID = previousID
        } else {
            staleID = nil
        }
        session.requestQuickOpen()
        let request = try #require(session.quickOpenRequest)
        await session.scanQuickOpen(request.id)
        let query = "同名"
        let matches = try #require(session.quickOpenSnapshot?.matches(query).hits)
        #expect(matches.count == 2)
        #expect(session.tabs.selectedID == draft)
        let hit = try #require(matches.first { $0.parentPath == "章" })
        #expect(session.chooseQuickOpenHit(request.id, hitID: UUID()) == false)
        if let sheet {
            let previousID = try #require(staleID)
            try #require(request.id != previousID)
            // Exercise the session boundary with a synthetic sheet, not OS IME or key delivery.
            let fieldEditor = NSTextView(frame: frame)
            fieldEditor.isFieldEditor = true
            sheet.contentView = fieldEditor
            try #require(sheet.makeFirstResponder(fieldEditor))
            window.simulatedSheet = sheet
            fieldEditor.setMarkedText(query, selectedRange: NSRange(location: query.utf16.count, length: 0),
                                      replacementRange: NSRange(location: NSNotFound, length: 0))
            try #require(session.quickOpenHasMarkedText && session.tabs.isComposing == false)
            let marked = fieldEditor.markedRange()
            let selection = fieldEditor.selectedRange()

            #expect(session.chooseQuickOpenHit(request.id, hitID: hit.id, query: query) == false)
            #expect(session.quickOpenRequest?.id == request.id)
            session.cancelQuickOpen(request.id)
            try #require(session.quickOpenRequest?.id == request.id)
            #expect(session.quickOpenSnapshot?.matches(query).hits.map(\.id) == matches.map(\.id))
            #expect(session.readyQuickOpenSelectionID == nil)
            #expect(session.tabs.tabs.count == 1 && session.tabs.selectedID == draft)
            #expect(sheet.firstResponder === fieldEditor && fieldEditor.hasMarkedText())
            #expect(fieldEditor.markedRange() == marked && fieldEditor.selectedRange() == selection)
            #expect(fieldEditor.string == query)

            fieldEditor.unmarkText()
            try #require(session.quickOpenHasMarkedText == false)
            #expect(session.chooseQuickOpenHit(previousID, hitID: hit.id, query: query) == false)
            session.cancelQuickOpen(previousID)
            try #require(session.quickOpenRequest?.id == request.id)
        }
        if choice == .cancel || choice == .cancelAfterSheetComposition {
            session.cancelQuickOpen(request.id)
            #expect(session.quickOpenRequest == nil)
            #expect(session.chooseQuickOpenHit(request.id, hitID: hit.id, query: query) == false)
        } else {
            try #require(session.chooseQuickOpenHit(request.id, hitID: hit.id, query: query))
            #expect(session.readyQuickOpenSelectionID == nil, "Read only after the sheet closes.")
            if choice == .changedFile {
                expectedDiskBytes = Data("更新した本文".utf8)
                try expectedDiskBytes.write(to: target)
            }
            if choice == .hidePane { session.workspaceDocumentsLayoutChanged(width: nil) }
            if choice == .compositionStarts { session.tabs.setComposing(true, in: draft) }
        }
        window.simulatedSheet = nil
        session.quickOpenSheetDidClose()
        if let open = session.readyQuickOpenSelectionID { await session.openQuickOpenSelection(open) }

        if choice == .open || choice == .openAfterSheetComposition {
            #expect(session.tabs.selectedTab?.document.source == "章の本文")
            #expect(session.tabs.selectedTab?.isReadOnly == false)
        } else if let existingID {
            #expect(session.tabs.tabs.count == 2)
            #expect(session.tabs.selectedID == existingID)
            #expect(session.tabs.selectedTab?.document.source == "編集中の章")
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baselineVersion)
            let checkpoint = try #require(session.tabs.recoveryDraft(for: existingID))
            #expect(try await store.drafts() == [checkpoint])
            #expect(session.comparisonRequestID == nil, "Comparison requires a separate action.")
            if choice == .externalEditBeforeSearch {
                let change = try #require(session.reopenedDiskChange)
                session.requestReopenedDiskComparison(change.id)
                await session.readOriginalComparison(try #require(session.comparisonRequestID)) { _ in
                    Issue.record("Name search already read and verified the selected disk version.")
                    return nil
                }
                let comparison = try #require(session.comparisonReport)
                #expect(comparison.comparison.diskStatus == .modified)
                #expect(comparison.comparison.disk.originalBytes == expectedDiskBytes)
                #expect(comparison.comparison.draftSource == "編集中の章")
                #expect(session.tabs.recoveryDraft(for: existingID) == checkpoint)
                session.dismissOriginalComparison(comparison.id)
            } else {
                #expect(session.reopenedDiskChange == nil)
            }
        } else {
            #expect(session.tabs.tabs.count == 1)
            #expect(session.tabs.selectedID == draft)
            if choice == .changedFile { #expect(session.fileNotice != nil) }
        }
        #expect(session.tabs.tabs.first(where: { $0.id == draft })?.document.source == "下書き")
        #expect(session.isBusy == false)
        #expect(try Data(contentsOf: first) == Data("別の本文".utf8))
        #expect(try Data(contentsOf: target) == expectedDiskBytes)
        await recovery.waitForCurrentWorker()
    }

    private final class SheetStateWindow: NSWindow {
        var simulatedSheet: NSWindow?
        override var attachedSheet: NSWindow? { simulatedSheet }
    }
}
