import AppKit
import Darwin
import Foundation
import HazakuraNextCore
@testable import HazakuraNext
import Testing

@MainActor
struct WorkspaceFolderSourceSearchTests {
    enum Scenario: CaseIterable {
        case openDefaultMatch, openLaterMatch, changedEditorSource, draft, externallyChangedOriginal, changedOnDisk, invalidatedReport, cancel
    }

    @Test func nativeMenuSeparatesDocumentAndWorkspaceSearchShortcuts() throws {
        _ = NSApplication.shared
        let delegate = ScratchApplicationDelegate(source: "")
        let edit = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
        let current = try #require(edit.item(withTitle: "原文を検索…"))
        let workspace = try #require(edit.item(withTitle: WorkspaceMenuLanguage.japanese.workspaceSourceSearchTitle))
        #expect(current.keyEquivalent == "f" && current.keyEquivalentModifierMask == .command)
        let shiftedF = (workspace.keyEquivalent == "f" && workspace.keyEquivalentModifierMask == [.command, .shift]) ||
            (workspace.keyEquivalent == "F" && workspace.keyEquivalentModifierMask == .command)
        #expect(shiftedF)
        #expect(current.action != workspace.action)
        #expect(!delegate.validateMenuItem(workspace))
    }

    @Test(arguments: Scenario.allCases)
    func diskSearchDoesNotChangeSourcesAndOnlyJumpsFromACurrentResult(_ scenario: Scenario) async throws {
        _ = NSApplication.shared
        let canonical = try #require(FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        })
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-folder-search-\(UUID())", directoryHint: .isDirectory)
        let folder = root.appending(path: "章", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = folder.appending(path: "同名.md")
        let body = "前書きと春のしおりと春のしおり\n春のしおり"
        let source = "😀序章\r\n\(body)"
        // Changing the heading leaves every match at the same UTF-16 range.
        let changedSource = "😀終章\r\n\(body)"
        try Data(source.utf8).write(to: target)
        let saved = try await SelectedTextFile.read(from: target)
        try Data("検索対象外".utf8).write(to: root.appending(path: "同名.md"))
        let store = DraftRecoveryStore(directory: root.appending(path: ".recovery"))
        let recovery = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "未保存の原稿", recovery: recovery)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: true)
        defer { withExtendedLifetime(window) {} }
        session.window = window
        session.workspaceDocumentsLayoutChanged(width: 950)
        let original = try #require(session.tabs.selectedID)
        session.requestFolderCatalog(in: .sidebar)
        let folderID = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(folderID, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }
        try #require(session.sidebarFolderCatalog != nil)
        var draft: RecoveryDraft?
        var draftTabID: UUID?
        let draftSource = "編集中の別の本文"
        if scenario == .draft || scenario == .externallyChangedOriginal {
            session.requestOpenForEditing()
            let request = try #require(session.openRequest)
            await session.openSelectedFileForEditing(request) { _ in SelectedOpenAccess(droppedURL: target) }
            let document = try #require(session.tabs.selectedID)
            try #require(document != original)
            draftTabID = document
            session.applyCommittedSource(draftSource, to: document)
            await recovery.waitForCurrentWorker()
            draft = session.tabs.recoveryDraft(for: document)
            session.selectTab(original)
        }
        if scenario == .externallyChangedOriginal {
            try Data(changedSource.utf8).write(to: target)
            let changedFile = try await SelectedTextFile.read(from: target)
            try #require(changedFile.identity == saved.identity)
        }

        session.requestWorkspaceSourceSearch()
        let request = try #require(session.quickOpenRequest)
        #expect(request.searchesContents)
        let report = try #require(await session.searchWorkspaceSource(request.id, query: "春のしおり"))
        #expect(report.result.hits.count == 1)
        let hit = try #require(report.result.hits.first)
        #expect(hit.matchCount == 3 && hit.firstLine == 2 && hit.parentPath == "章")
        // The emoji and CRLF each contribute two UTF-16 units before the two matches on line 2.
        #expect(hit.matches.map(\.line) == [2, 2, 3])
        #expect(hit.matches.map(\.id) == [10, 16, 22])
        let later = try #require(hit.matches.dropFirst().first)
        #expect(session.tabs.selectedID == original)
        #expect(session.chooseWorkspaceSourceHit(request.id, reportID: UUID(), hitID: hit.id, matchID: later.id) == false)
        if scenario == .openLaterMatch {
            // An offset inside a match is not a match ID; the same request can still accept the exact ID.
            #expect(session.chooseWorkspaceSourceHit(request.id, reportID: report.id, hitID: hit.id, matchID: later.id + 1) == false)
            try #require(session.quickOpenRequest?.id == request.id)
            #expect(session.readyQuickOpenSelectionID == nil)
        }
        if scenario == .invalidatedReport {
            session.resetWorkspaceSourceSearch(request.id)
            #expect(session.chooseWorkspaceSourceHit(request.id, reportID: report.id, hitID: hit.id, matchID: later.id) == false)
            session.dismissQuickOpen(request.id)
        } else if scenario == .cancel {
            session.dismissQuickOpen(request.id)
            #expect(session.chooseWorkspaceSourceHit(request.id, reportID: report.id, hitID: hit.id, matchID: later.id) == false)
        } else {
            let matchID: Int? = scenario == .openDefaultMatch ? nil : later.id
            try #require(session.chooseWorkspaceSourceHit(request.id, reportID: report.id, hitID: hit.id, matchID: matchID))
            #expect(session.readyQuickOpenSelectionID == nil)
            if scenario == .changedOnDisk { try Data(changedSource.utf8).write(to: target) }
            session.quickOpenSheetDidClose()
            let open = try #require(session.readyQuickOpenSelectionID)
            await session.openQuickOpenSelection(open)
        }
        switch scenario {
        case .openDefaultMatch, .openLaterMatch, .changedEditorSource:
            let opened = try #require(session.tabs.selectedTab)
            #expect(opened.document.source == source)
            let reveal = try #require(session.readySourceRevealID)
            #expect(session.sourceRevealNeedsFocus(reveal, documentID: opened.id))
            if scenario == .changedEditorSource {
                #expect(session.takeSourceReveal(reveal, documentID: opened.id, editorSource: changedSource) == nil)
                #expect(session.fileNotice != nil)
            } else {
                let range = try #require(session.takeSourceReveal(reveal, documentID: opened.id, editorSource: source))
                #expect(range == NSRange(location: scenario == .openDefaultMatch ? 10 : 16, length: 5))
            }
            #expect(session.takeSourceReveal(reveal, documentID: opened.id, editorSource: source) == nil)
        case .draft, .externallyChangedOriginal:
            let checkpoint = try #require(draft)
            let tabID = try #require(draftTabID)
            #expect(session.tabs.selectedID == tabID)
            #expect(session.tabs.selectedTab?.document.source == draftSource)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == saved.version)
            #expect(session.tabs.tabs.count == 2)
            #expect(session.readySourceRevealID == nil)
            #expect(session.fileNotice?.contains("移動しませんでした") == true)
            #expect(session.comparisonRequestID == nil)
            if scenario == .externallyChangedOriginal {
                let notice = try #require(session.reopenedDiskChange)
                session.requestReopenedDiskComparison(notice.id)
                await session.readOriginalComparison(try #require(session.comparisonRequestID)) { _ in
                    Issue.record("The search result already verified and read this disk version.")
                    return nil
                }
                let comparison = try #require(session.comparisonReport)
                #expect(comparison.comparison.diskStatus == .modified)
                #expect(comparison.comparison.disk.originalBytes == Data(changedSource.utf8))
                #expect(comparison.comparison.draftSource == draftSource)
                session.dismissOriginalComparison(comparison.id)
            } else {
                #expect(session.reopenedDiskChange == nil)
            }
            #expect(session.tabs.recoveryDraft(for: tabID) == checkpoint)
            #expect(try await store.drafts() == [checkpoint])
        case .changedOnDisk, .invalidatedReport, .cancel:
            session.quickOpenSheetDidClose()
            #expect(session.readyQuickOpenSelectionID == nil)
            #expect(session.tabs.selectedID == original)
            #expect(session.tabs.tabs.count == 1)
            #expect(session.readySourceRevealID == nil)
            #expect(session.reopenedDiskChange == nil)
            if scenario == .changedOnDisk { #expect(session.fileNotice != nil) }
        }
        #expect(session.tabs.tabs.first(where: { $0.id == original })?.document.source == "未保存の原稿")
        let disk = try await SelectedTextFile.read(from: target)
        let diskChanged = scenario == .changedOnDisk || scenario == .externallyChangedOriginal
        #expect(disk.originalBytes == Data((diskChanged ? changedSource : source).utf8))
        if !diskChanged { #expect(disk.version == saved.version) }
        #expect(!session.isBusy)
        await recovery.waitForCurrentWorker()
    }
}
