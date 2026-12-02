import AppKit
import Darwin
import Foundation
import HazakuraNextCore
@testable import HazakuraNext
import Testing

@MainActor
struct WorkspaceQuickOpenSessionTests {
    enum Choice: CaseIterable { case open, existingDraft, changedFile, cancel, hidePane, compositionStarts }

    @Test func quickOpenKeepsTheFirstGenerationShortcutWithoutACurrentWorkspace() throws {
        _ = NSApplication.shared
        let delegate = ScratchApplicationDelegate(source: "")
        let file = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        let item = try #require(file.item(withTitle: WorkspaceMenuLanguage.japanese.quickOpenTitle))
        #expect(item.keyEquivalent == "p" && item.keyEquivalentModifierMask == .command)
        #expect(delegate.validateMenuItem(item) == false)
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
        try Data("章の本文".utf8).write(to: target)
        let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: root.appending(path: ".recovery")))
        let session = WorkspaceSession(source: "下書き", recovery: recovery)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: true)
        defer { withExtendedLifetime(window) {} }
        session.window = window
        session.workspaceDocumentsLayoutChanged(width: 950)
        let draft = try #require(session.tabs.selectedID)
        #expect(session.canRequestQuickOpen == false)
        session.requestFolderCatalog(in: .sidebar)
        let folder = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(folder, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }

        var existingID: UUID?
        if choice == .existingDraft {
            session.requestOpenForEditing()
            let open = try #require(session.openRequest)
            await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(droppedURL: target) }
            let document = try #require(session.tabs.selectedID)
            existingID = document
            session.applyCommittedSource("編集中の章", to: document)
            await recovery.waitForCurrentWorker()
            session.selectTab(draft)
        }
        session.requestQuickOpen()
        let request = try #require(session.quickOpenRequest)
        await session.scanQuickOpen(request.id)
        let matches = try #require(session.quickOpenSnapshot?.matches("同名").hits)
        #expect(matches.count == 2)
        #expect(session.tabs.selectedID == draft)
        let hit = try #require(matches.first { $0.parentPath == "章" })
        #expect(session.chooseQuickOpenHit(request.id, hitID: UUID()) == false)
        if choice == .cancel {
            session.dismissQuickOpen(request.id)
            #expect(session.chooseQuickOpenHit(request.id, hitID: hit.id) == false)
        } else {
            try #require(session.chooseQuickOpenHit(request.id, hitID: hit.id))
            #expect(session.readyQuickOpenSelectionID == nil, "Read only after the sheet closes.")
            if choice == .changedFile { try Data("更新した本文".utf8).write(to: target) }
            if choice == .hidePane { session.workspaceDocumentsLayoutChanged(width: nil) }
            if choice == .compositionStarts { session.tabs.setComposing(true, in: draft) }
        }
        session.quickOpenSheetDidClose()
        if let open = session.readyQuickOpenSelectionID { await session.openQuickOpenSelection(open) }

        if choice == .open {
            #expect(session.tabs.selectedTab?.document.source == "章の本文")
            #expect(session.tabs.selectedTab?.isReadOnly == false)
        } else if choice == .existingDraft {
            #expect(session.tabs.tabs.count == 2)
            #expect(session.tabs.selectedID == existingID)
            #expect(session.tabs.selectedTab?.document.source == "編集中の章")
        } else {
            #expect(session.tabs.tabs.count == 1)
            #expect(session.tabs.selectedID == draft)
            if choice == .changedFile { #expect(session.fileNotice != nil) }
        }
        #expect(session.tabs.tabs.first(where: { $0.id == draft })?.document.source == "下書き")
        #expect(session.isBusy == false)
        #expect(try Data(contentsOf: first) == Data("別の本文".utf8))
        #expect(try Data(contentsOf: target) == Data((choice == .changedFile ? "更新した本文" : "章の本文").utf8))
        await recovery.waitForCurrentWorker()
    }
}
