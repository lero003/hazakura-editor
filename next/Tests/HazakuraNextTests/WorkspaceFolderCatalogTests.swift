import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import Testing

@MainActor
struct WorkspaceFolderCatalogTests {
    @Test func sidebarReselectionCanTreatPackagesAsDirectoriesWithoutEnablingFileSelection() {
        _ = NSApplication.shared
        let regular = ScratchWorkspaceView.makeFolderPanel()
        #expect(regular.treatsFilePackagesAsDirectories == false)
        let reselection = ScratchWorkspaceView.makeFolderPanel(treatsPackagesAsDirectories: true)
        #expect(reselection.treatsFilePackagesAsDirectories)
        #expect(reselection.canChooseDirectories && !reselection.canChooseFiles)
        #expect(reselection.resolvesAliases == false)
        #expect(reselection.canDownloadUbiquitousContents == false)
    }

    @Test func sidebarRootReusesTheSelectionForRefreshAndReadOnlyOpening() async throws {
        try await withFixture { folder, _ in
            let session = WorkspaceSession(source: "未保存の原稿")
            let window = makeWindow()
            session.window = window
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            let startingID = session.tabs.selectedID
            session.requestFolderCatalog(in: .sidebar)
            let selectionID = try #require(session.folderCatalogRequest)
            weak var selection: SelectedOpenAccess?
            await session.readFolderCatalog(selectionID, chooseSidebarRoot: {
                let access = SelectedOpenAccess(droppedURL: folder)
                selection = access
                return access
            }) {
                Issue.record("The initial sidebar read must use the selected URL.")
                return nil
            }
            let initial = try #require(session.sidebarFolderCatalog)
            #expect(selection != nil)

            try Data("new file".utf8).write(to: folder.appending(path: "README"))
            #expect(session.requestSidebarRefresh(reportID: initial.id))
            let refreshID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(refreshID) {
                Issue.record("Refreshing the selected root must not open a second picker.")
                return nil
            }
            let refreshed = try #require(session.sidebarFolderCatalog)
            #expect(refreshed.id == refreshID)
            let entry = try #require(refreshed.catalog.entries.first(where: { $0.name == "README" }))
            #expect(session.prepareSidebarFolderEntry(reportID: refreshed.id, presentationID: presentationID, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            #expect(opening.hasStarted)
            await session.readPreparedFolderEntry(opening.id) { _ in
                Issue.record("Opening a row in the selected root must not open a second picker.")
                return nil
            }
            #expect(session.tabs.selectedTab?.document.source == "new file")
            #expect(session.tabs.selectedTab?.isReadOnly == true)
            #expect(session.tabs.tabs.first(where: { $0.id == startingID })?.document.source == "未保存の原稿")

            session.dismissSidebarFolderCatalog(refreshed.id)
            #expect(session.sidebarFolderCatalog == nil)
            #expect(selection == nil)
        }
    }

    @Test func recentWorkspaceReopensAfterRelaunchWithoutPickingOrChangingTheDraft() async throws {
        try await withFixture { parent, _ in
            let folder = parent.appending(path: "合成ワークスペース", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let panelPath = try #require(folder.path(percentEncoded: false).precomposedStringWithCanonicalMapping
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed))
            let panelURL = try #require(URL(string: "file://" + panelPath))
            let suite = "hazakura-next-tests.recent-workspace.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let firstStore = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let child = folder.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)

            let firstSession = WorkspaceSession(source: "", recentWorkspaceStore: firstStore)
            let window = makeWindow()
            firstSession.window = window
            firstSession.requestFolderCatalog(in: .sidebar)
            let selection = try #require(firstSession.folderCatalogRequest)
            await firstSession.readFolderCatalog(selection, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: panelURL) }) { nil }
            #expect(firstSession.recentWorkspace?.name == folder.lastPathComponent)
            firstSession.window = nil

            try Data("# 新しい章".utf8).write(to: folder.appending(path: "新しい章.md"))
            let secondStore = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let secondSession = WorkspaceSession(source: "", recentWorkspaceStore: secondStore)
            secondSession.window = window
            let draftID = try #require(secondSession.tabs.selectedID)
            secondSession.applyCommittedSource("未保存の原稿", to: draftID)
            secondSession.restoreWorkspaceOnLaunch()
            let resume = try #require(secondSession.folderCatalogRequest)
            await secondSession.readFolderCatalog(resume, reselectRecentRoot: { _ in
                Issue.record("A valid recent folder must not open a picker.")
                return nil
            }) { nil }
            let root = try #require(secondSession.sidebarFolderCatalog)
            #expect(root.catalog.names.contains("新しい章.md"))
            #expect(root.catalog.subfolders.map(\.name) == ["章"])
            #expect(secondSession.canReuseSidebarRootAccess)
            #expect(secondSession.tabs.selectedID == draftID)
            #expect(secondSession.tabs.selectedTab?.document.source == "未保存の原稿")
            #expect(secondSession.tabs.tabs.count == 1)
            withExtendedLifetime(window) {}
        }
    }

    enum PositionResumeCase: CaseIterable { case unchanged, editedOnDisk, unsavedEdit }

    @Test(arguments: PositionResumeCase.allCases)
    func workspaceResumeRestoresPositionOnlyForTheSameDiskVersion(scenario: PositionResumeCase) async throws {
        try await withFixture { folder, _ in
            let url = folder.appending(path: "位置.md")
            let exact = "# 👩‍💻\r\n本文と選択範囲\r\n"
            try Data(exact.utf8).write(to: url)
            let suite = "hazakura-next-tests.recent-position.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: folder.appending(path: ".recovery")))
            let window = makeWindow()
            defer { window.contentView = nil }
            let session = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: store)
            session.window = window
            session.requestFolderCatalog(in: .sidebar)
            let choice = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(choice, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: folder) }) { nil }
            session.requestOpenForEditing()
            let open = try #require(session.openRequest)
            await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(droppedURL: url) }
            let tab = try #require(session.tabs.selectedTab)
            let scroll = TextKitEditor.makeScrollView(initialText: exact, documentID: tab.id, coordinator: nil)
            window.contentView = scroll
            let text = try #require(scroll.documentView as? NSTextView)
            let selection = NSRange(location: "# 👩‍💻\r\n".utf16.count, length: 2)
            text.setSelectedRange(selection)
            _ = window.makeFirstResponder(nil) // Quit need not have editor focus.
            if scenario == .unsavedEdit { session.applyCommittedSource(exact + "未保存", to: tab.id) }
            session.rememberWorkspaceTabsOnExit()
            session.window = nil

            let current = scenario == .editedOnDisk ? "# 👩‍💻\r\n内容と選択範囲\r\n" : exact
            if scenario == .editedOnDisk { try Data(current.utf8).write(to: url) } // Same inode and UTF-16 length.
            let reopened = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: store)
            reopened.window = window
            reopened.requestRecentWorkspace()
            let resume = try #require(reopened.folderCatalogRequest)
            await reopened.readFolderCatalog(resume) { nil }
            let resumed = try #require(reopened.tabs.selectedTab)
            #expect(resumed.document.source == current)
            #expect(resumed.isDirty == false)
            if scenario == .unchanged {
                // The new editor may exist before its first usable layout. Its default
                // selection must not replace the still-pending position on another exit.
                window.contentView = TextKitEditor.makeScrollView(initialText: current, documentID: resumed.id, coordinator: nil)
                reopened.rememberWorkspaceTabsOnExit()
                let rootRecord = try #require(store.load())
                #expect(store.loadTabs(for: rootRecord)?.tabs.first?.position?.editor.selection == selection)
            }
            let position = reopened.takeInitialEditorPosition(for: resumed.id, source: current)
            #expect(position?.selection == (scenario == .unchanged ? selection : nil))
            #expect(reopened.takeInitialEditorPosition(for: resumed.id, source: current) == nil)
            #expect(try Data(contentsOf: url) == Data(current.utf8))
        }
    }

    @Test(arguments: [false, true])
    func resumedInactiveEditorsWaitForSelectionWithoutLosingTheirPendingPosition(hasExistingDraft: Bool) async throws {
        try await withFixture { folder, _ in
            // Keep recovery outside the selected folder as in the app. A first
            // checkpoint can create its directory while workspace tabs are being read.
            let workspace = folder.appending(path: "workspace", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
            let first = workspace.appending(path: "前の原稿.md")
            let second = workspace.appending(path: "後の原稿.md")
            let source = "# 👩‍💻\r\n本文と選択範囲\r\n"
            try Data(source.utf8).write(to: first)
            try Data("後の本文".utf8).write(to: second)
            let suite = "hazakura-next-tests.deferred-editor.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: folder.appending(path: ".recovery")))
            let window = makeWindow()
            defer { window.contentView = nil }
            let session = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: store)
            session.window = window
            _ = try await selectSidebarRoot(workspace, in: session)
            for url in [first, second] {
                session.requestOpenForEditing()
                let open = try #require(session.openRequest)
                await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(droppedURL: url) }
            }
            let firstOriginal = try #require(session.tabs.tabs.first { $0.document.source == source })
            let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: firstOriginal.id, coordinator: nil)
            window.contentView = scroll
            let text = try #require(scroll.documentView as? NSTextView)
            let selection = (source as NSString).range(of: "選択")
            text.setSelectedRange(selection)
            session.rememberWorkspaceTabsOnExit()
            session.window = nil
            window.contentView = nil

            let reopened = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: store)
            reopened.window = window
            let starterID = try #require(reopened.tabs.selectedID)
            if hasExistingDraft { reopened.applyCommittedSource("既存の下書き", to: starterID) }
            reopened.requestRecentWorkspace()
            await reopened.readFolderCatalog(try #require(reopened.folderCatalogRequest)) { nil }
            let firstTab = try #require(reopened.tabs.tabs.first { $0.document.source == source })
            let secondTab = try #require(reopened.tabs.tabs.first { $0.document.source == "後の本文" })
            let selected = try #require(reopened.tabs.selectedTab)
            #expect(selected.id == (hasExistingDraft ? starterID : secondTab.id))
            #expect(reopened.editorTabs.map(\.id) == [selected.id])
            let expectedOrder = (hasExistingDraft ? [starterID] : []) + [firstTab.id, secondTab.id]
            #expect(reopened.tabs.tabs.map(\.id) == expectedOrder)

            // Complete fixture I/O before installing the view, so its picker tasks never run.
            let host = NSHostingController(rootView: ScratchWorkspaceView(session: reopened).defaultAppStorage(defaults))
            window.setContentSize(NSSize(width: 900, height: 600))
            window.contentViewController = host
            defer {
                window.contentViewController = nil
                reopened.window = nil
            }
            let initialEditors = try await nativeEditors(in: host.view, afterActivating: selected.document.source)
            try #require(initialEditors.count == 1)
            let initialEditor = try #require(initialEditors.first)
            #expect(reopened.takeInitialEditorPosition(for: firstTab.id, source: source) == nil)
            reopened.rememberWorkspaceTabsOnExit()
            let record = try #require(store.load())
            #expect(store.loadTabs(for: record)?.tabs.first?.position?.editor.selection == selection)

            // IME must not activate or consume the still-unvisited tab.
            reopened.tabs.setComposing(true, in: selected.id)
            reopened.selectTab(firstTab.id)
            #expect(reopened.tabs.selectedID == selected.id)
            #expect(reopened.editorTabs.map(\.id) == [selected.id])
            reopened.tabs.setComposing(false, in: selected.id)

            reopened.selectTab(firstTab.id)
            let firstVisit = try await nativeEditors(in: host.view, afterActivating: source)
            try #require(firstVisit.count == 2)
            #expect(firstVisit.contains { $0 === initialEditor })
            let firstEditor = try #require(firstVisit.first { $0.string == source })
            #expect(firstEditor.selectedRange() == selection)
            let visitedEditors = Set(firstVisit.map(ObjectIdentifier.init))

            firstEditor.insertText("未保存", replacementRange: NSRange(location: source.utf16.count, length: 0))
            await recovery.waitForCurrentWorker()
            let editedSource = source + "未保存"
            try #require(reopened.tabs.selectedTab?.document.source == editedSource)
            let newSelection = NSRange(location: 0, length: 0)
            firstEditor.setSelectedRange(newSelection)
            reopened.selectTab(selected.id)
            let switchedBack = try await nativeEditors(in: host.view, afterActivating: selected.document.source)
            #expect(Set(switchedBack.map(ObjectIdentifier.init)) == visitedEditors)
            reopened.selectTab(firstTab.id)
            let revisited = try await nativeEditors(in: host.view, afterActivating: editedSource)
            #expect(Set(revisited.map(ObjectIdentifier.init)) == visitedEditors)
            #expect(firstEditor.selectedRange() == newSelection, "Reselecting a mounted editor must not replay the saved selection.")
            #expect(reopened.tabs.selectedTab?.isDirty == true)
            #expect(window.isVisible == false)
            #expect(try Data(contentsOf: first) == Data(source.utf8))
        }
    }

    private func nativeEditors(in host: NSView, afterActivating source: String) async throws -> [NSTextView] {
        func collect(in view: NSView) -> [NSTextView] {
            if let text = view as? NSTextView, text.enclosingScrollView?.documentView === text { return [text] }
            return view.subviews.flatMap { collect(in: $0) }
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while true {
            host.layoutSubtreeIfNeeded()
            let editors = collect(in: host)
            // Wait for SwiftUI to apply the new active state, not for a guessed delay or count.
            let editableSources = editors.filter(\.isEditable).map(\.string)
            if editableSources == [source] { return editors }
            try #require(clock.now < deadline, "Expected hosted editable buffer: \(source); found: \(editableSources)")
            try Task.checkCancellation()
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    enum SavedLeafChange: CaseIterable { case none, replacement, symlink, movedRoot }

    @Test(arguments: SavedLeafChange.allCases)
    func recentWorkspaceReopensSavedTabsWithoutReplacingDrafts(change: SavedLeafChange) async throws {
        try await withFixture { parent, _ in
            let folder = parent.appending(path: "作業", directoryHint: .isDirectory)
            let child = folder.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let first = folder.appending(path: "原稿.md")
            let second = child.appending(path: "原稿.md")
            let outside = parent.appending(path: "範囲外.md")
            let hidden = child.appending(path: ".下書き.md")
            try Data("非表示".utf8).write(to: hidden)
            try Data("前置き".utf8).write(to: first)
            try Data("本文".utf8).write(to: second)
            try Data("対象外".utf8).write(to: outside)
            let suite = "hazakura-next-tests.recent-tabs.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: parent.appending(path: ".recovery")))
            let store = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let session = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: store)
            session.window = window
            session.requestFolderCatalog(in: .sidebar)
            let choice = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(choice, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: folder) }) { nil }

            for file in [outside, hidden, first, second] {
                session.requestOpenForEditing()
                let request = try #require(session.openRequest)
                await session.openSelectedFileForEditing(request) { _ in SelectedOpenAccess(droppedURL: file) }
                if file == outside {
                    // Keep this as a standalone file outside the selected workspace.
                    let offer = try #require(session.folderCatalogRequest)
                    await session.readFolderCatalog(offer, chooseSidebarRoot: { nil }) { nil }
                } else {
                    #expect(session.folderCatalogRequest == nil)
                }
            }
            #expect(session.tabs.selectedTab?.document.source == "本文")
            let listed = try #require(session.sidebarFolderCatalog)
            session.dismissSidebarFolderCatalog(listed.id)
            #expect(session.sidebarFolderCatalog == nil)
            session.rememberWorkspaceTabsOnExit()
            session.window = nil
            let moved = parent.appending(path: "移動先", directoryHint: .isDirectory)
            let missingSavedTab = change == .replacement || change == .symlink
            if change == .movedRoot { try FileManager.default.moveItem(at: folder, to: moved) }
            if missingSavedTab {
                try FileManager.default.moveItem(at: second, to: child.appending(path: "別名.md"))
                if change == .replacement {
                    try Data("差し替え".utf8).write(to: second)
                } else {
                    try FileManager.default.createSymbolicLink(at: second, withDestinationURL: outside)
                }
            }

            let reopened = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: store)
            reopened.window = window
            let scratchID = try #require(reopened.tabs.selectedID)
            if missingSavedTab { reopened.applyCommittedSource("未保存の原稿", to: scratchID) }
            reopened.restoreWorkspaceOnLaunch()
            #expect(reopened.folderCatalogRequest == nil) // Explicitly dismissed above.
            #expect(reopened.tabs.tabs.count == 1)
            reopened.requestRecentWorkspace()
            let resume = try #require(reopened.folderCatalogRequest)
            await reopened.readFolderCatalog(resume, reselectRecentRoot: { _ in
                #expect(change == .movedRoot)
                return SelectedOpenAccess(droppedURL: moved)
            }) { nil }
            let restored = reopened.tabs.tabs.filter { $0.id != scratchID }
            #expect(restored.map(\.document.source) == (missingSavedTab ? ["前置き"] : ["前置き", "本文"]))
            #expect(restored.allSatisfy { !$0.isReadOnly && !$0.isDirty })
            if missingSavedTab {
                #expect(reopened.tabs.selectedID == scratchID)
                #expect(reopened.tabs.selectedTab?.document.source == "未保存の原稿")
                #expect(reopened.fileNotice?.contains("1") == true)
                reopened.rememberWorkspaceTabsOnExit()
                let record = try #require(store.load())
                #expect(store.loadTabs(for: record)?.tabs.count == 2)
            } else {
                let selected = try #require(reopened.tabs.selectedTab)
                #expect(selected.document.source == "本文")
                reopened.applyCommittedSource("編集中の本文", to: selected.id)
                reopened.requestRecentWorkspace()
                let retry = try #require(reopened.folderCatalogRequest)
                await reopened.readFolderCatalog(retry) { nil }
                #expect(reopened.tabs.tabs.map(\.id) == restored.map(\.id))
                #expect(reopened.tabs.selectedTab?.document.source == "編集中の本文")
            }
            let currentRoot = change == .movedRoot ? moved : folder
            #expect(try Data(contentsOf: currentRoot.appending(path: "原稿.md")) == Data("前置き".utf8))
            #expect(try Data(contentsOf: outside) == Data("対象外".utf8))
            if change != .symlink {
                let currentLeaf = currentRoot.appending(path: "章").appending(path: "原稿.md")
                #expect(try Data(contentsOf: currentLeaf) == Data((change == .replacement ? "差し替え" : "本文").utf8))
                if change == .none {
                    let root = try #require(reopened.sidebarFolderCatalog)
                    let row = try #require(root.catalog.subfolders.first { $0.name == "章" })
                    try #require(reopened.requestSidebarSubfolder(reportID: root.id, childID: row.id))
                    let childRequest = try #require(reopened.folderCatalogRequest)
                    await reopened.readFolderCatalog(childRequest) { nil }
                    try #require(reopened.sidebarFolderCatalog?.id == childRequest)
                    await recovery.waitForCurrentWorker()
                    await (try #require(reopened.requestOriginalSave())).value
                    #expect(try Data(contentsOf: currentLeaf) == Data("編集中の本文".utf8))
                    let refreshed = try #require(reopened.sidebarFolderCatalog)
                    #expect(refreshed.id != childRequest)
                    #expect(refreshed.catalog.names == ["原稿.md"])
                }
            }
        }
    }

    @Test func reopensThirtyTwoWorkspaceManuscriptsInOrderWithTheSelectedTab() async throws {
        try await withFixture { parent, _ in
            let workspace = parent.appending(path: "原稿", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let names = (1...32).map { "章\($0)" }
            let files = try names.map { name in
                let url = workspace.appending(path: name + ".md")
                try Data(name.utf8).write(to: url, options: .withoutOverwriting)
                return url
            }
            let suite = "hazakura-next-tests.many-tabs.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: parent.appending(path: ".recovery")))
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            let session = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: history)
            session.window = window
            _ = try await selectSidebarRoot(workspace, in: session)
            _ = session.prepareTabClose() // Use all 32 slots for saved manuscripts.
            try #require(session.tabs.tabs.isEmpty)
            var batch = SystemDocumentSelection()
            batch.append(files)
            try #require(session.requestSystemDocumentOpen(batch))
            await session.readSystemDocuments(try #require(session.systemDocumentRequestID))
            try #require(session.tabs.tabs.map(\.document.source) == names)
            session.selectTab(session.tabs.tabs[24].id)
            session.rememberWorkspaceTabsOnExit()
            session.window = nil

            let reopened = WorkspaceSession(source: "", recovery: recovery, recentWorkspaceStore: history)
            reopened.window = window
            reopened.requestRecentWorkspace()
            await reopened.readFolderCatalog(try #require(reopened.folderCatalogRequest)) { nil }
            #expect(reopened.tabs.tabs.map(\.document.source) == names)
            #expect(reopened.tabs.selectedTab?.document.source == names[24])
        }
    }

    @Test func resumingReorderedSameNameTabsUsesSavedFilesAndPreservesRecovery() async throws {
        try await withFixture { parent, _ in
            let workspace = parent.appending(path: "作業", directoryHint: .isDirectory)
            let child = workspace.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let rootFile = workspace.appending(path: "原稿.md")
            let childFile = child.appending(path: "原稿.md")
            let rootBytes = Data("# ルートの保存版\r\n".utf8)
            let childBytes = Data("# 子フォルダの保存版\n".utf8)
            try rootBytes.write(to: rootFile, options: .withoutOverwriting)
            try childBytes.write(to: childFile, options: .withoutOverwriting)
            let suite = "hazakura-next-tests.reordered-workspace.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            // Creating a checkpoint must not change the selected workspace directory.
            let recoveryDirectory = parent.appending(path: ".recovery", directoryHint: .isDirectory)
            let oldDraft: RecoveryDraft
            do {
                let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
                let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: recoveryDirectory))
                let window = makeWindow()
                let session = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
                session.window = window
                defer {
                    session.window = nil
                    withExtendedLifetime(window) {}
                }
                _ = try await selectSidebarRoot(workspace, in: session)
                for url in [childFile, rootFile] {
                    session.requestOpenForEditing()
                    await session.openSelectedFileForEditing(try #require(session.openRequest)) { _ in
                        SelectedOpenAccess(droppedURL: url)
                    }
                }
                let originals = session.tabs.tabs.filter { $0.originalSaveBaseline != nil }
                try #require(originals.map { $0.originalSaveBaseline?.originalBytes } == [childBytes, rootBytes])
                let childID = originals[0].id
                let rootID = originals[1].id
                session.selectTab(childID)
                try #require(session.tabs.selectedID == childID)
                session.moveTab(rootID, relativeTo: childID, after: false)
                #expect(session.tabs.tabs.filter { $0.originalSaveBaseline != nil }.map(\.id) == [rootID, childID])
                #expect(session.tabs.selectedID == childID)

                let unsaved = "# 未保存の続稿\n"
                session.applyCommittedSource(unsaved, to: childID)
                oldDraft = try #require(session.tabs.recoveryDraft(for: childID))
                #expect(oldDraft.source == unsaved)
                await queue.waitForCurrentWorker()
                #expect(try await queue.candidates() == [oldDraft])
                // Exercise the history hook, not AppKit's actual quit or confirmation flow.
                session.rememberWorkspaceTabsOnExit()
            }

            let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: recoveryDirectory))
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            let reopened = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
            reopened.window = window
            #expect(reopened.sidebarFolderCatalog == nil)
            #expect(reopened.tabs.tabs.map(\.document.source) == [""])
            let record = try #require(history.load())
            // Select the second tab on resume, not the first-tab fallback.
            #expect(history.loadTabs(for: record)?.selectedIndex == 1)
            reopened.requestRecentWorkspace()
            await reopened.readFolderCatalog(try #require(reopened.folderCatalogRequest), reselectRecentRoot: { _ in
                Issue.record("The remembered workspace must resume without a new selection.")
                return nil
            }) { nil }

            let resumed = reopened.tabs.tabs
            #expect(resumed.map { Data($0.document.source.utf8) } == [rootBytes, childBytes])
            #expect(resumed.map { $0.originalSaveBaseline?.originalBytes } == [rootBytes, childBytes])
            #expect(resumed.allSatisfy { !$0.isDirty && !$0.isReadOnly })
            #expect(resumed.map { reopened.tabQualifier(for: $0, in: .japanese) } == ["作業/", "章/"])
            let selected = try #require(reopened.tabs.selectedTab)
            try #require(selected.originalSaveBaseline?.originalBytes == childBytes)
            #expect(try await queue.candidates() == [oldDraft])
            #expect(try Data(contentsOf: rootFile) == rootBytes)
            #expect(try Data(contentsOf: childFile) == childBytes)

            // Save a new edit to the same original that had the old unsaved draft.
            let newSource = "# 再開後の明示保存\n"
            reopened.applyCommittedSource(newSource, to: selected.id)
            await (try #require(reopened.requestOriginalSave())).value
            await queue.waitForCurrentWorker()
            #expect(try Data(contentsOf: childFile) == Data(newSource.utf8))
            #expect(try Data(contentsOf: rootFile) == rootBytes)
            #expect(reopened.tabs.selectedTab?.isDirty == false)
            #expect(try await queue.candidates() == [oldDraft])
        }
    }

    @Test func resumedSameNameManuscriptsKeepTheirOriginalsThroughQuickOpenAndSaveConflict() async throws {
        try await withFixture { parent, _ in
            let workspace = parent.appending(path: "作業", directoryHint: .isDirectory)
            let child = workspace.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let rootFile = workspace.appending(path: "原稿.md")
            let childFile = child.appending(path: "原稿.md")
            let rootBytes = Data("# ルートの原稿\r\n".utf8)
            let childSource = "# 子フォルダの原稿 cafe\u{301}\r\n"
            let bom = Data([0xEF, 0xBB, 0xBF])
            let childBytes = bom + Data(childSource.utf8)
            try rootBytes.write(to: rootFile, options: .withoutOverwriting)
            try childBytes.write(to: childFile, options: .withoutOverwriting)
            let suite = "hazakura-next-tests.same-name-lifecycle.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let recoveryDirectory = parent.appending(path: ".recovery", directoryHint: .isDirectory)
            let previousDraft: RecoveryDraft
            do {
                let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
                let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: recoveryDirectory))
                let window = makeWindow()
                defer { withExtendedLifetime(window) {} }
                let previous = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
                previous.window = window
                _ = try await selectSidebarRoot(workspace, in: previous)
                for file in [rootFile, childFile] {
                    previous.requestOpenForEditing()
                    await previous.openSelectedFileForEditing(try #require(previous.openRequest)) { _ in
                        SelectedOpenAccess(droppedURL: file)
                    }
                }
                let rootTab = try #require(previous.tabs.tabs.first { $0.originalSaveBaseline?.originalBytes == rootBytes })
                let childTab = try #require(previous.tabs.selectedTab)
                try #require(childTab.originalSaveBaseline?.originalBytes == childBytes)
                previous.applyCommittedSource(childSource + "前回の未保存稿\r\n", to: childTab.id)
                previousDraft = try #require(previous.tabs.recoveryDraft(for: childTab.id))
                await queue.waitForCurrentWorker()
                try #require(try await queue.candidates() == [previousDraft])
                previous.selectTab(rootTab.id)
                previous.rememberWorkspaceTabsOnExit()
            }

            let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let record = try #require(history.load())
            let saved = try #require(history.loadTabs(for: record))
            #expect(saved.tabs.map(\.components) == [[Data("原稿.md".utf8)], [Data("章".utf8), Data("原稿.md".utf8)]])
            #expect(saved.selectedIndex == 0)
            let store = DraftRecoveryStore(directory: recoveryDirectory)
            let queue = RecoveryCheckpointQueue(store: store)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            let reopened = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
            reopened.window = window
            reopened.workspaceDocumentsLayoutChanged(width: 900)
            #expect(reopened.sidebarFolderCatalog == nil)
            #expect(reopened.tabs.tabs.map(\.document.source) == [""])
            reopened.requestRecentWorkspace()
            await reopened.readFolderCatalog(try #require(reopened.folderCatalogRequest), reselectRecentRoot: { _ in
                Issue.record("The remembered workspace must resume without a new selection.")
                return nil
            }) {
                Issue.record("Resuming must not ask for another folder.")
                return nil
            }
            let resumed = reopened.tabs.tabs
            try #require(resumed.map { $0.originalSaveBaseline?.originalBytes } == [rootBytes, childBytes])
            #expect(resumed.map { Data($0.document.source.utf8) } == [rootBytes, Data(childSource.utf8)])
            #expect(resumed.allSatisfy { !$0.isDirty && !$0.isReadOnly })
            let tabIDs = resumed.map(\.id)
            let childTab = resumed[1]
            try #require(reopened.tabs.selectedID == resumed[0].id)
            #expect(try await store.drafts() == [previousDraft])

            reopened.requestQuickOpen()
            let search = try #require(reopened.quickOpenRequest)
            await reopened.scanQuickOpen(search.id)
            let snapshot = try #require(reopened.quickOpenSnapshot)
            let sameName = snapshot.matches("原稿.md").hits
            #expect(sameName.count == 2)
            #expect(Set(sameName.map(\.parentPath)) == Set(["", "章"]))
            let query = "章/原稿.md"
            let hits = snapshot.matches(query).hits
            try #require(hits.count == 1)
            let hit = hits[0]
            #expect(hit.name == "原稿.md" && hit.parentPath == "章")
            try #require(reopened.chooseQuickOpenHit(search.id, hitID: hit.id, query: query))
            reopened.quickOpenSheetDidClose()
            await reopened.openQuickOpenSelection(try #require(reopened.readyQuickOpenSelectionID))
            try #require(reopened.tabs.selectedID == childTab.id)
            #expect(reopened.tabs.tabs.map(\.id) == tabIDs)
            #expect(reopened.tabs.selectedTab?.originalSaveBaseline?.version == childTab.originalSaveBaseline?.version)

            let savedSource = childSource + "明示保存した続き\r\n"
            let savedBytes = bom + Data(savedSource.utf8)
            reopened.applyCommittedSource(savedSource, to: childTab.id)
            #expect(try Data(contentsOf: childFile) == childBytes)
            await (try #require(reopened.requestOriginalSave())).value
            let savedBaseline = try #require(reopened.tabs.selectedTab?.originalSaveBaseline)
            try #require(savedBaseline.originalBytes == savedBytes)
            #expect(try Data(contentsOf: childFile) == savedBytes)
            #expect(try Data(contentsOf: rootFile) == rootBytes)
            #expect(reopened.tabs.selectedID == childTab.id)
            #expect(reopened.tabs.selectedTab?.isDirty == false)
            #expect(reopened.selectedOriginalSaveConflict == nil)
            #expect(try await store.drafts() == [previousDraft])

            let localSource = savedSource + "手元だけの推敲\r\n"
            reopened.applyCommittedSource(localSource, to: childTab.id)
            let localDraft = try #require(reopened.tabs.recoveryDraft(for: childTab.id))
            #expect(Data(localDraft.source.utf8) == Data(localSource.utf8))

            // Append to the saved file itself, not an atomic replacement with a different identity.
            let externalAppend = Data("外部で追記した本文\n".utf8)
            do {
                let handle = try FileHandle(forWritingTo: childFile)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: externalAppend)
            }
            let externalBytes = savedBytes + externalAppend
            let external = try await SelectedTextFile.read(from: childFile)
            try #require(external.identity == savedBaseline.identity)
            try #require(external.version != savedBaseline.version && external.originalBytes == externalBytes)
            await (try #require(reopened.requestOriginalSave())).value
            let conflict = try #require(reopened.selectedOriginalSaveConflict)
            #expect(reopened.comparisonRequestID == nil)
            #expect(try Data(contentsOf: childFile) == externalBytes)
            #expect(try await store.drafts() == [previousDraft, localDraft])

            reopened.performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
            let comparisonID = try #require(reopened.comparisonRequestID)
            await reopened.readOriginalComparison(comparisonID) { _ in
                Issue.record("The held original must be compared without another selection.")
                return nil
            }
            let comparison = try #require(reopened.comparisonReport?.comparison)
            #expect(comparison.diskStatus == .modified)
            #expect(comparison.baseline.version == savedBaseline.version)
            #expect(comparison.baseline.originalBytes == savedBytes)
            #expect(comparison.disk.version == external.version)
            #expect(comparison.disk.originalBytes == externalBytes)
            #expect(Data(comparison.draftSource.utf8) == Data(localSource.utf8))
            #expect(comparison.draftByteStatus == .compared(matchesBaseline: false, matchesDisk: false))
            #expect(reopened.tabs.selectedID == childTab.id)
            reopened.dismissOriginalComparison(comparisonID)

            #expect(reopened.tabs.tabs.map(\.id) == tabIDs)
            #expect(reopened.tabs.selectedID == childTab.id)
            #expect(reopened.tabs.tabs.map { Data($0.document.source.utf8) } == [rootBytes, Data(localSource.utf8)])
            #expect(reopened.tabs.selectedTab?.isDirty == true)
            #expect(reopened.tabs.selectedTab?.originalSaveBaseline?.version == savedBaseline.version)
            #expect(reopened.selectedOriginalSaveConflict?.id == conflict.id)
            #expect(reopened.tabs.recoveryDraft(for: childTab.id) == localDraft)
            #expect(try await store.drafts() == [previousDraft, localDraft])
            #expect(try Data(contentsOf: rootFile) == rootBytes)
            #expect(try Data(contentsOf: childFile) == externalBytes)
        }
    }

    enum LegacyResumeChange: CaseIterable { case none, diskBytes, diskVersionOnly }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP], LegacyResumeChange.allCases)
    func recentWorkspaceResumesLegacyTabsOnlyForTheRememberedDiskVersion(
        encoding: SelectedTextFile.LegacyJapaneseEncoding, change: LegacyResumeChange
    ) async throws {
        try await withFixture { parent, _ in
            let workspace = parent.appending(path: "作業", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
            let file = workspace.appending(path: "旧原稿.md")
            let other = workspace.appending(path: "続き.md")
            // These legacy fixtures also decode as UTF-8, but with different text.
            let originalBytes = Data([0xC2, 0xB6, 0x0D, 0x0A])
            let changedBytes = Data([0xC2, 0xB7, 0x0D, 0x0A])
            let source = encoding == .shiftJIS ? "ﾂｶ\r\n" : "其\r\n"
            let otherSource = "続きの保存版\n"
            try originalBytes.write(to: file, options: .withoutOverwriting)
            try Data(otherSource.utf8).write(to: other, options: .withoutOverwriting)
            let suite = "hazakura-next-tests.legacy-workspace.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let recoveryDirectory = parent.appending(path: ".recovery", directoryHint: .isDirectory)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            let baseline: SelectedTextFile
            do {
                let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
                let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: recoveryDirectory))
                let session = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
                session.window = window
                _ = try await selectSidebarRoot(workspace, in: session)
                session.requestOpenForEditing()
                await session.openSelectedFileForEditing(try #require(session.openRequest)) { _ in
                    SelectedOpenAccess(droppedURL: other)
                }
                try #require(session.tabs.selectedTab?.document.source == otherSource)
                session.requestOpenForEditing(legacyEncoding: encoding)
                await session.openSelectedFileForEditing(try #require(session.openRequest)) { requested in
                    #expect(requested == encoding)
                    return SelectedOpenAccess(droppedURL: file)
                }
                let tab = try #require(session.tabs.selectedTab)
                baseline = try #require(tab.originalSaveBaseline)
                try #require(baseline.format.encoding == .legacyJapanese(encoding))
                #expect(tab.document.source == source)
                #expect(baseline.originalBytes == originalBytes)
                session.rememberWorkspaceTabsOnExit()
            }

            if change == .diskBytes { try changedBytes.write(to: file) } // Same file, same length.
            if change != .none {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                                      ofItemAtPath: file.path)
            }
            let beforeResume = try await SelectedTextFile.read(from: file, legacyEncoding: encoding)
            try #require(beforeResume.identity == baseline.identity)
            try #require((beforeResume.version == baseline.version) == (change == .none))
            try #require(beforeResume.originalBytes == (change == .diskBytes ? changedBytes : originalBytes))

            let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: recoveryDirectory))
            let reopened = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
            reopened.window = window
            #expect(reopened.sidebarFolderCatalog == nil)
            #expect(reopened.tabs.tabs.map(\.document.source) == [""])
            reopened.requestRecentWorkspace()
            await reopened.readFolderCatalog(try #require(reopened.folderCatalogRequest), reselectRecentRoot: { _ in
                Issue.record("Resuming the same workspace must not ask to select it again.")
                return nil
            }) { nil }
            #expect(reopened.sidebarFolderCatalog != nil)
            let afterResume = try await SelectedTextFile.read(from: file, legacyEncoding: encoding)
            #expect(afterResume.originalBytes == beforeResume.originalBytes)
            #expect(afterResume.version == beforeResume.version)
            #expect(try Data(contentsOf: other) == Data(otherSource.utf8))

            if change != .none {
                #expect(reopened.tabs.tabs.map(\.document.source) == [otherSource])
                #expect(reopened.fileNotice?.contains("1件開けませんでした") == true)
                #expect(reopened.fileNotice?.contains("文字コードを指定して開く") == true)
                return
            }

            #expect(reopened.tabs.tabs.map(\.document.source) == [otherSource, source])
            let resumed = try #require(reopened.tabs.selectedTab)
            let resumedBaseline = try #require(resumed.originalSaveBaseline)
            try #require(resumedBaseline.format.encoding == .legacyJapanese(encoding))
            #expect(resumedBaseline.originalBytes == originalBytes)
            #expect(resumedBaseline.version == baseline.version)
            #expect(resumed.isReadOnly == false)
            #expect(resumed.isDirty == false)

            reopened.applyCommittedSource(source + "本\r\n", to: resumed.id)
            #expect(try Data(contentsOf: file) == originalBytes)
            await (try #require(reopened.requestOriginalSave())).value
            let appendix = Data(encoding == .shiftJIS ? [0x96, 0x7B, 0x0D, 0x0A] : [0xCB, 0xDC, 0x0D, 0x0A])
            let expected = originalBytes + appendix
            #expect(try Data(contentsOf: file) == expected)
            #expect(reopened.tabs.selectedID == resumed.id)
            #expect(reopened.tabs.selectedTab?.originalSaveBaseline?.format.encoding == .legacyJapanese(encoding))
            #expect(reopened.tabs.selectedTab?.originalSaveBaseline?.originalBytes == expected)
            #expect(reopened.tabs.selectedTab?.isDirty == false)
            #expect(try Data(contentsOf: other) == Data(otherSource.utf8))
        }
    }

    @Test func recentWorkspaceAtCapacityGuidesRetryWithoutSuggestingAnEncodingChange() async throws {
        try await withFixture { parent, _ in
            let workspace = parent.appending(path: "作業", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
            let plain = workspace.appending(path: "続き.md")
            let legacy = workspace.appending(path: "旧原稿.md")
            let plainSource = "続きの保存版\n"
            let legacySource = "ﾂｶ\r\n"
            let plainBytes = Data(plainSource.utf8)
            let legacyBytes = Data([0xC2, 0xB6, 0x0D, 0x0A]) // Valid UTF-8 too, but with different text.
            try plainBytes.write(to: plain, options: .withoutOverwriting)
            try legacyBytes.write(to: legacy, options: .withoutOverwriting)
            let suite = "hazakura-next-tests.resume-at-capacity.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: parent.appending(path: ".recovery")))
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            let previous = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
            previous.window = window
            _ = try await selectSidebarRoot(workspace, in: previous)
            previous.requestOpenForEditing()
            await previous.openSelectedFileForEditing(try #require(previous.openRequest)) { _ in
                SelectedOpenAccess(droppedURL: plain)
            }
            previous.requestOpenForEditing(legacyEncoding: .shiftJIS)
            await previous.openSelectedFileForEditing(try #require(previous.openRequest)) { _ in
                SelectedOpenAccess(droppedURL: legacy)
            }
            previous.rememberWorkspaceTabsOnExit()
            previous.window = nil
            let rootRecord = try #require(history.load())
            let saved = try #require(history.loadTabs(for: rootRecord))
            try #require(saved.tabs.count == 2 && saved.selectedIndex == 1)
            try #require(saved.tabs.last?.legacyVersion?.encoding == .shiftJIS)
            let savedRecord = try #require(defaults.persistentDomain(forName: suite) as? [String: Data])

            let reopened = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
            reopened.window = window
            let draftID = try #require(reopened.tabs.selectedID)
            for _ in 1..<ScratchTabs.limit { reopened.newTab() }
            reopened.selectTab(draftID)
            let draftSource = "いま編集中の下書き\n"
            reopened.applyCommittedSource(draftSource, to: draftID)
            let draft = try #require(reopened.tabs.recoveryDraft(for: draftID))
            let fullIDs = reopened.tabs.tabs.map(\.id)
            try #require(fullIDs.count == ScratchTabs.limit && reopened.tabs.selectedTab?.isDirty == true)
            await queue.waitForCurrentWorker()
            try #require(try await queue.candidates() == [draft])

            @MainActor func resume() async throws -> UUID {
                reopened.requestRecentWorkspace()
                let request = try #require(reopened.folderCatalogRequest)
                await reopened.readFolderCatalog(request, reselectRecentRoot: { _ in
                    Issue.record("The remembered workspace must resume without a new selection.")
                    return nil
                }) { nil }
                return request
            }

            let fullRequest = try await resume()
            #expect(reopened.sidebarFolderCatalog?.id == fullRequest)
            #expect(Set(reopened.sidebarFolderCatalog?.catalog.names ?? []) == Set([plain.lastPathComponent, legacy.lastPathComponent]))
            #expect(reopened.fileNotice?.contains("タブに空きがないため") == true)
            #expect(reopened.fileNotice?.contains("もう一度再開") == true)
            #expect(reopened.fileNotice?.contains("文字コードを指定して開く") == false)
            #expect(reopened.tabs.tabs.map(\.id) == fullIDs)
            #expect(reopened.tabs.selectedID == draftID)
            #expect(reopened.tabs.selectedTab?.document.source == draftSource)
            #expect(reopened.tabs.selectedTab?.isDirty == true)
            // A partial resume must not replace the saved tab list even at the exit hook.
            reopened.rememberWorkspaceTabsOnExit()
            #expect((defaults.persistentDomain(forName: suite) as? [String: Data]) == savedRecord)
            #expect(try await queue.candidates() == [draft])
            #expect(try Data(contentsOf: plain) == plainBytes)
            #expect(try Data(contentsOf: legacy) == legacyBytes)

            for id in fullIDs.suffix(saved.tabs.count) {
                reopened.selectTab(id)
                try #require(reopened.tabs.selectedID == id && reopened.tabs.selectedTab?.isDirty == false)
                reopened.prepareTabClose()
            }
            let keptIDs = Array(fullIDs.dropLast(saved.tabs.count))
            try #require(reopened.tabs.tabs.map(\.id) == keptIDs)
            reopened.selectTab(draftID)
            let retry = try await resume()
            #expect(reopened.sidebarFolderCatalog?.id == retry)
            #expect(reopened.fileNotice == nil)
            #expect(Array(reopened.tabs.tabs.prefix(keptIDs.count).map(\.id)) == keptIDs)
            let restored = reopened.tabs.tabs.dropFirst(keptIDs.count)
            #expect(restored.map(\.document.source) == [plainSource, legacySource])
            #expect(restored.map { $0.originalSaveBaseline?.originalBytes } == [plainBytes, legacyBytes])
            #expect(restored.last?.originalSaveBaseline?.format.encoding == .legacyJapanese(.shiftJIS))
            #expect(restored.allSatisfy { !$0.isDirty && !$0.isReadOnly })
            #expect(reopened.tabs.selectedID == draftID)
            #expect(reopened.tabs.selectedTab?.document.source == draftSource)
            #expect(reopened.tabs.selectedTab?.isDirty == true)
            #expect((defaults.persistentDomain(forName: suite) as? [String: Data]) == savedRecord)
            #expect(try await queue.candidates() == [draft])
            #expect(try Data(contentsOf: plain) == plainBytes)
            #expect(try Data(contentsOf: legacy) == legacyBytes)
        }
    }

    @Test func recentWorkspaceDoesNotBindAnAlreadyOpenPathToASecondEditableTab() async throws {
        try await withFixture { parent, _ in
            let folder = parent.appending(path: "作業", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = folder.appending(path: "原稿.md")
            let other = folder.appending(path: "続き.md")
            let originalBytes = Data("前回開いた原稿\r\n".utf8)
            let otherBytes = Data("再開できる原稿\n".utf8)
            try originalBytes.write(to: file, options: .withoutOverwriting)
            try otherBytes.write(to: other, options: .withoutOverwriting)
            let suite = "hazakura-next-tests.resume-occupied-path.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let history = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let store = DraftRecoveryStore(directory: parent.appending(path: ".recovery"))
            let queue = RecoveryCheckpointQueue(store: store)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            @MainActor func open(_ url: URL, in session: WorkspaceSession) async throws {
                session.requestOpenForEditing()
                await session.openSelectedFileForEditing(try #require(session.openRequest)) { _ in
                    SelectedOpenAccess(droppedURL: url)
                }
            }
            let previous = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
            previous.window = window
            _ = try await selectSidebarRoot(folder, in: previous)
            try await open(file, in: previous)
            try await open(other, in: previous)
            previous.rememberWorkspaceTabsOnExit()
            previous.window = nil

            let parked = parent.appending(path: "一時保管.md")
            let interim = parent.appending(path: "置き換え版.md")
            try FileManager.default.moveItem(at: file, to: parked)
            let interimBytes = Data("別実体の原稿\n".utf8)
            try interimBytes.write(to: file, options: .withoutOverwriting)
            let reopened = WorkspaceSession(source: "", recovery: queue, recentWorkspaceStore: history)
            reopened.window = window
            try await open(file, in: reopened)
            // Opening a file in the remembered folder restores the sidebar without switching tabs.
            await reopened.readFolderCatalog(try #require(reopened.folderCatalogRequest)) { nil }
            let active = try #require(reopened.tabs.selectedTab)
            let activeBaseline = try #require(active.originalSaveBaseline)
            let edited = "別実体を編集中\n"
            reopened.applyCommittedSource(edited, to: active.id)
            await queue.waitForCurrentWorker()
            let draft = try #require(reopened.tabs.recoveryDraft(for: active.id))
            try FileManager.default.moveItem(at: file, to: interim)
            try FileManager.default.moveItem(at: parked, to: file)

            reopened.requestRecentWorkspace()
            await reopened.readFolderCatalog(try #require(reopened.folderCatalogRequest)) { nil }
            let sources = reopened.tabs.tabs.map(\.document.source)
            #expect(sources == ["", edited, "再開できる原稿\n"])
            #expect(reopened.tabs.selectedID == active.id)
            #expect(reopened.tabs.selectedTab?.originalSaveBaseline?.version == activeBaseline.version)
            #expect(reopened.fileNotice?.contains("1件開けませんでした") == true)
            #expect(try await store.drafts() == [draft])
            #expect(try Data(contentsOf: file) == originalBytes)
            #expect(try Data(contentsOf: interim) == interimBytes)
            #expect(try Data(contentsOf: other) == otherBytes)
        }
    }

    @Test func movedOrReplacedRecentWorkspaceRequiresASelectionAndCancelKeepsTheDraft() async throws {
        try await withFixture { parent, _ in
            let original = parent.appending(path: "前回の原稿", directoryHint: .isDirectory)
            let moved = parent.appending(path: "移動した原稿", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            let suite = "hazakura-next-tests.recent-workspace.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let session = WorkspaceSession(source: "", recentWorkspaceStore: store)
            let window = makeWindow()
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("残しておく原稿", to: draftID)
            session.requestFolderCatalog(in: .sidebar)
            let selection = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(selection, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: original) }) { nil }
            let previous = try #require(session.sidebarFolderCatalog)
            try FileManager.default.moveItem(at: original, to: moved)
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            try Data("別の原稿".utf8).write(to: original.appending(path: "別物.md"))
            try Data("移動前の原稿".utf8).write(to: moved.appending(path: "原稿.md"))

            session.restoreWorkspaceOnLaunch()
            let automatic = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(automatic, reselectRecentRoot: { _ in
                Issue.record("Automatic restore must not request a new folder grant.")
                return nil
            }) { nil }
            #expect(session.sidebarFolderCatalog?.id == previous.id)

            session.requestRecentWorkspace()
            let cancelled = try #require(session.folderCatalogRequest)
            var failure: RecentWorkspaceStore.OpenError?
            await session.readFolderCatalog(cancelled, reselectRecentRoot: {
                failure = $0
                return nil
            }) { nil }
            // Foundation can report an unusable bookmark without locating its moved target.
            #expect(failure == .changed || failure == .expired)
            #expect(session.sidebarFolderCatalog?.id == previous.id)
            #expect(store.load()?.name == "前回の原稿")
            #expect(session.tabs.selectedTab?.document.source == "残しておく原稿")
            #expect(session.isBusy == false)

            session.requestRecentWorkspace()
            let reauthorized = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reauthorized, reselectRecentRoot: { reason in
                #expect(reason == .changed || reason == .expired)
                return SelectedOpenAccess(droppedURL: moved)
            }) { nil }
            #expect(session.sidebarFolderCatalog?.catalog.names == ["原稿.md"])
            #expect(store.load()?.name == "移動した原稿")
            #expect(session.tabs.selectedID == draftID)
            #expect(session.tabs.selectedTab?.document.source == "残しておく原稿")
            withExtendedLifetime(window) {}
        }
    }

    @Test func recentWorkspaceDoesNotListAReplacementAtTheOriginalPath() async throws {
        try await withFixture { parent, _ in
            let original = parent.appending(path: "作業場", directoryHint: .isDirectory)
            let moved = parent.appending(path: "移動先", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            let remembered = try await SelectedFolderCatalog.read(from: original)
            try FileManager.default.moveItem(at: original, to: moved)
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await SelectedFolderCatalog.readRecentWorkspace(from: original, matching: remembered.workspaceRootFingerprint)
            }
        }
    }

    @Test func recentWorkspaceCannotListAnInaccessibleFolder() async throws {
        try await withFixture { folder, catalog in
            let suite = "hazakura-next-tests.recent-workspace.\(UUID())"
            let store = try #require(RecentWorkspaceStore(suiteName: suite, scope: .local))
            let record = try await RecentWorkspaceStore.makeRecord(for: folder, catalog: catalog, scope: .local)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

            await #expect(throws: RecentWorkspaceStore.OpenError.accessDenied) {
                _ = try await store.read(record)
            }
        }
    }

    @Test func sidebarKeepsItsCatalogAndDraftWhenAFileExceedsTheLineCount() async throws {
        try await withFixture { folder, _ in
            let url = folder.appending(path: "many-lines")
            let bytes = Data(repeating: 0x0A, count: 100_000)
            try bytes.write(to: url, options: .withoutOverwriting)
            let session = WorkspaceSession(source: "原稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let selectedID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存の原稿", to: selectedID)
            let drafts = session.tabs.recoveryDrafts
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let request = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(request, chooseSidebarRoot: {
                SelectedOpenAccess(droppedURL: folder)
            }) { nil }
            let report = try #require(session.sidebarFolderCatalog)
            let entry = try #require(report.catalog.entries.first { $0.name == "many-lines" })
            try #require(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentation, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            await session.readPreparedFolderEntry(opening.id) { _ in
                Issue.record("The selected root should be reused without another picker.")
                return nil
            }
            #expect(session.fileNotice?.contains("10万行") == true)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            #expect(session.tabs.selectedID == selectedID)
            #expect(session.tabs.tabs.count == 1)
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(try Data(contentsOf: url) == bytes)
            #expect(!session.isBusy)
        }
    }

    enum SidebarReopenCase: CaseIterable { case sameFile, full, modified, replaced }

    @Test(arguments: SidebarReopenCase.allCases)
    func sidebarReturnsToTheExistingDraftWithoutBindingAReplacement(_ scenario: SidebarReopenCase) async throws {
        try await withFixture { folder, _ in
            let file = folder.appending(path: "原稿.md")
            let other = folder.appending(path: "別の原稿.md")
            try Data("別の原稿".utf8).write(to: other, options: .withoutOverwriting)
            let store = DraftRecoveryStore(directory: folder.appending(path: ".recovery", directoryHint: .isDirectory))
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "初稿", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let initial = try #require(session.tabs.selectedID)
            session.requestOpenForEditing()
            await session.openSelectedFileForEditing(try #require(session.openRequest)) { _ in
                SelectedOpenAccess(droppedURL: file)
            }
            let tab = try #require(session.tabs.selectedTab)
            let baseline = try #require(tab.originalSaveBaseline)
            session.applyCommittedSource("手元の推敲\r\n", to: tab.id)
            await queue.waitForCurrentWorker()
            let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
            let expectedDisk: Data
            if scenario == .replaced {
                expectedDisk = Data("差し替えられた合成原稿\n".utf8)
                try expectedDisk.write(to: file, options: .atomic)
                let replacement = try await SelectedTextFile.read(from: file)
                try #require(replacement.workspaceTabFingerprint != baseline.workspaceTabFingerprint)
            } else if scenario == .modified {
                let addition = Data("外部の追記\n".utf8)
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                try handle.write(contentsOf: addition)
                try handle.close()
                expectedDisk = baseline.originalBytes + addition
            } else {
                expectedDisk = baseline.originalBytes
            }
            if scenario == .full {
                for _ in session.tabs.tabs.count..<ScratchTabs.limit { session.newTab() }
            }
            session.selectTab(initial)
            let ids = session.tabs.tabs.map(\.id)
            let report = try await selectSidebarRoot(folder, in: session)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            let entry = try #require(report.catalog.entries.first { $0.name == file.lastPathComponent })
            #expect(session.canOfferSidebarFolderEntry(entry))
            if scenario == .full {
                let newEntry = try #require(report.catalog.entries.first { $0.name == other.lastPathComponent })
                #expect(!session.canOfferSidebarFolderEntry(newEntry))
                #expect(!session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentation, entryID: newEntry.id))
            }
            try #require(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentation, entryID: entry.id))
            await session.readPreparedFolderEntry(try #require(session.folderEntryOpening?.id)) { _ in
                Issue.record("An existing sidebar folder must not require a second picker.")
                return nil
            }
            #expect(session.tabs.selectedID == (scenario == .replaced ? initial : tab.id))
            #expect(session.tabs.tabs.map(\.id) == ids)
            #expect(session.tabs.tabs.first(where: { $0.id == tab.id })?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await store.drafts() == [draft])
            #expect(try Data(contentsOf: file) == expectedDisk)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            let change = session.reopenedDiskChange
            if scenario == .replaced {
                #expect(session.fileNotice?.contains("原本の版") == true)
                #expect(change == nil)
            } else if scenario == .modified {
                #expect(session.canSaveOriginal)
                #expect(session.comparisonRequestID == nil)
                let notice = try #require(change)
                session.requestReopenedDiskComparison(notice.id)
                await session.readOriginalComparison(try #require(session.comparisonRequestID)) { _ in
                    Issue.record("Returning from the sidebar already read the selected disk version.")
                    return nil
                }
                let comparison = try #require(session.comparisonReport)
                #expect(comparison.comparison.diskStatus == .modified)
                #expect(comparison.comparison.disk.originalBytes == expectedDisk)
                #expect(comparison.comparison.draftSource == "手元の推敲\r\n")
                #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
                #expect(try Data(contentsOf: file) == expectedDisk)
            } else {
                #expect(session.fileNotice == nil)
                #expect(session.canSaveOriginal)
            }
        }
    }

    @Test func sidebarRootOpensTextForEditingAndSavesAfterTheListCloses() async throws {
        try await withFixture { folder, _ in
            let file = folder.appending(path: "設定.unknown")
            let bom = Data([0xEF, 0xBB, 0xBF])
            let original = bom + Data("名前=合成\r\n次の行\n".utf8)
            try original.write(to: file, options: .withoutOverwriting)
            let otherFile = folder.appending(path: "原稿.md")
            let otherBytes = try Data(contentsOf: otherFile)
            let store = DraftRecoveryStore(directory: folder.appending(path: ".recovery", directoryHint: .isDirectory))
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "初稿", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            let draftSource = "別タブの未保存原稿\r\n"
            session.applyCommittedSource(draftSource, to: draftID)
            let draft = try #require(session.tabs.recoveryDraft(for: draftID))
            await queue.waitForCurrentWorker()

            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let reportID = try #require(session.folderCatalogRequest)
            weak var selection: SelectedOpenAccess?
            await session.readFolderCatalog(reportID, chooseSidebarRoot: {
                let access = SelectedOpenAccess(droppedURL: folder)
                selection = access
                return access
            }) {
                Issue.record("The sidebar must read the explicitly selected root.")
                return nil
            }
            let report = try #require(session.sidebarFolderCatalog)
            let entry = try #require(report.catalog.entries.first { $0.name == file.lastPathComponent })
            try #require(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentationID, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            try #require(opening.hasStarted)
            await session.readPreparedFolderEntry(opening.id) { _ in
                Issue.record("Opening a row in the retained root must not request another selection.")
                return nil
            }

            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.id != draftID)
            try #require(tab.isReadOnly == false)
            #expect(tab.originalSaveBaseline?.originalBytes == original)
            #expect(session.tabs.recoveryDraft(for: tab.id) == nil)
            #expect(session.canSaveOriginal == false)
            let edited = "名前=編集\r\n次の行\n末尾\r"
            session.applyCommittedSource(edited, to: tab.id)
            await queue.waitForCurrentWorker()
            #expect(session.canSaveOriginal)
            #expect(try Data(contentsOf: file) == original)

            session.dismissSidebarFolderCatalog(report.id)
            #expect(session.sidebarFolderCatalog == nil)
            #expect(selection != nil, "The editable tab must hold the selection independently of the list.")
            let save = try #require(session.requestOriginalSave())
            await save.value

            let expected = bom + Data(edited.utf8)
            #expect(try Data(contentsOf: file) == expected)
            #expect(try Data(contentsOf: otherFile) == otherBytes)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == expected)
            #expect(session.tabs.tabs.first(where: { $0.id == draftID })?.document.source == draftSource)
            #expect(session.tabs.recoveryDrafts == [draft])
            #expect(try await store.drafts() == [draft])
            session.prepareTabClose()
            #expect(session.tabs.tabs.map(\.id) == [draftID])
            #expect(selection == nil, "Closing the saved tab must release its remaining selection.")
        }
    }

    @Test(arguments: [false, true])
    func sidebarWithoutOriginalAccessKeepsAnEditableDraftAndSavesToANewName(_ usesSaveAs: Bool) async throws {
        try await withFixture { folder, _ in
            let file = folder.appending(path: "保存元.md")
            let bom = Data([0xEF, 0xBB, 0xBF])
            let source = "# もとの原稿\r\n"
            let originalBytes = bom + Data(source.utf8)
            try originalBytes.write(to: file, options: .withoutOverwriting)
            let store = DraftRecoveryStore(directory: folder.appending(path: ".recovery"))
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "別タブ", recovery: queue)
            let (window, view) = try attachNativeEditor(to: session)
            defer { window.close() }
            let starter = try #require(session.tabs.selectedID)

            let observed = try await openSidebarEntryWithoutOriginalAccess(file, in: session)
            let tab = try #require(session.tabs.selectedTab)
            let tabIDs = session.tabs.tabs.map(\.id)
            try #require(tab.id != starter && tab.isReadOnly == false && session.canEditSource)
            let baseline = try #require(tab.originalSaveBaseline)
            #expect(baseline.version == observed.version)
            #expect(baseline.originalBytes == originalBytes && baseline.format.encoding == .utf8BOM)
            #expect(Data(tab.document.source.utf8) == Data(source.utf8))
            #expect(tab.isDirty == false && session.tabs.recoveryDraft(for: tab.id) == nil)
            #expect(session.canCheckOriginalDisk == false)

            let edited = "# 編集した原稿\r\n末尾\r"
            session.applyCommittedSource(edited, to: tab.id)
            let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
            await queue.waitForCurrentWorker()
            #expect(session.tabs.selectedTab?.isDirty == true)
            #expect(draft.source == edited)
            #expect(try await store.drafts() == [draft])
            #expect(session.canSaveOriginal == false && session.requestOriginalSave() == nil)
            #expect(try Data(contentsOf: file) == originalBytes)

            let destination = folder.appending(path: "別名.md")
            view.string = edited
            // Deliberately mark only in AppKit, without notifying the model.
            markText(in: view)
            try #require(view.hasMarkedText() && window.firstResponder === view && session.tabs.isComposing == false)
            #expect(session.canSaveDocument == false && session.canSaveAs == false)
            if usesSaveAs {
                #expect(session.requestSaveAs() == nil)
            } else {
                session.requestDocumentSave()
            }
            try #require(session.firstSaveRequest == nil, "Marked text must not request a save panel.")
            #expect(view.hasMarkedText())
            #expect(session.tabs.selectedID == tab.id && session.tabs.selectedTab?.isDirty == true)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await store.drafts() == [draft])
            #expect(try Data(contentsOf: file) == originalBytes)
            #expect(FileManager.default.fileExists(atPath: destination.path) == false)

            view.unmarkText()
            try #require(view.hasMarkedText() == false)
            #expect(session.canSaveDocument && session.canSaveAs)
            if usesSaveAs {
                try #require(session.requestSaveAs() != nil)
            } else {
                session.requestDocumentSave()
            }
            let request = try #require(session.firstSaveRequest)
            #expect(FileManager.default.fileExists(atPath: destination.path) == false)
            try #require(session.prepareFirstSaveDestination(request.id) != nil)
            #expect(request.attempt.priorOriginal?.version == observed.version)
            await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(droppedURL: destination))

            let saved = try #require(session.tabs.selectedTab)
            let expected = bom + Data(edited.utf8)
            #expect(session.tabs.tabs.map(\.id) == tabIDs && saved.id == tab.id)
            #expect(saved.document.revision == draft.revision && Data(saved.document.source.utf8) == Data(edited.utf8))
            #expect(saved.originalSaveBaseline?.name == destination.lastPathComponent)
            #expect(saved.originalSaveBaseline?.originalBytes == expected)
            #expect(try Data(contentsOf: destination) == expected)
            #expect(try Data(contentsOf: file) == originalBytes)
            #expect(saved.isDirty == false && session.tabs.recoveryDraft(for: tab.id) == nil)
            #expect(try await store.drafts().isEmpty)
        }
    }

    enum SidebarOriginalReselection: CaseIterable {
        case exact, changedBytes, differentLeaf, differentParent
    }

    @Test(arguments: SidebarOriginalReselection.allCases)
    func sidebarOriginalReselectionKeepsTheDraftAndRequiresTheExactObservedFile(_ scenario: SidebarOriginalReselection) async throws {
        try await withFixture { folder, _ in
            let file = folder.appending(path: "原稿.md")
            let picked: URL
            switch scenario {
            case .exact, .changedBytes:
                picked = file
            case .differentLeaf:
                picked = folder.appending(path: "別の名前.md")
            case .differentParent:
                let parent = folder.appending(path: "別の親", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                picked = parent.appending(path: file.lastPathComponent)
            }
            if picked != file {
                // Keep both names bound to the very same version: a path mismatch alone must prevent reattachment.
                try FileManager.default.linkItem(at: file, to: picked)
            }
            let store = DraftRecoveryStore(directory: folder.appending(path: ".recovery"))
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "別タブ", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let observed = try await openSidebarEntryWithoutOriginalAccess(file, in: session)
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.originalSaveBaseline?.version == observed.version)
            let tabIDs = session.tabs.tabs.map(\.id)
            let edited = "# 手元の変更\r\n"
            session.applyCommittedSource(edited, to: tab.id)
            let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
            await queue.waitForCurrentWorker()
            try #require(session.canCheckOriginalDisk == false && session.canSaveOriginal == false)

            var diskBytes = observed.originalBytes
            if scenario == .changedBytes {
                let suffix = Data("外部変更\r\n".utf8)
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: suffix)
                diskBytes.append(suffix)
            }
            let beforeRetry = try await SelectedTextFile.read(from: picked)
            try #require(beforeRetry.version.identifiesSameObject(as: observed.version))
            try #require((beforeRetry.version == observed.version) == (scenario != .changedBytes))
            try #require(beforeRetry.originalBytes == diskBytes)

            session.requestOpenForEditing()
            let request = try #require(session.openRequest)
            await session.openSelectedFileForEditing(request) { _ in SelectedOpenAccess(droppedURL: picked) }

            let current = try #require(session.tabs.selectedTab)
            #expect(session.tabs.tabs.map(\.id) == tabIDs && current.id == tab.id)
            #expect(current.isDirty && current.document.revision == draft.revision)
            #expect(Data(current.document.source.utf8) == Data(edited.utf8))
            #expect(current.originalSaveBaseline?.version == observed.version)
            #expect(current.originalSaveBaseline?.originalBytes == observed.originalBytes)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await store.drafts() == [draft])
            #expect(try Data(contentsOf: file) == diskBytes)

            if scenario == .exact {
                // This fixture is not a visible key window (required to show the comparison UI).
                try #require(session.canSaveOriginal)
                await (try #require(session.requestOriginalSave())).value
                #expect(try Data(contentsOf: file) == Data(edited.utf8))
                #expect(session.tabs.selectedTab?.id == tab.id && session.tabs.selectedTab?.isDirty == false)
                #expect(try await store.drafts().isEmpty)
            } else {
                #expect(session.canCheckOriginalDisk == false && session.canSaveOriginal == false)
                #expect(session.requestOriginalSave() == nil && session.canSaveDocument)
                #expect(try Data(contentsOf: file) == diskBytes)
            }
        }
    }

    enum UnboundTabCloseDestination: CaseIterable {
        case newName, cancelled, originalName
    }

    @Test(arguments: UnboundTabCloseDestination.allCases)
    func saveAndCloseFromSidebarWithoutOriginalAccess(_ choice: UnboundTabCloseDestination) async throws {
        try await withFixture { folder, _ in
            let file = folder.appending(path: "保存元.md")
            let bom = Data([0xEF, 0xBB, 0xBF])
            let originalBytes = bom + Data("# もとの原稿\r\n".utf8)
            try originalBytes.write(to: file, options: .withoutOverwriting)
            let store = DraftRecoveryStore(directory: folder.appending(path: ".recovery"))
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "別タブ", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let siblingID = try #require(session.tabs.selectedID)
            let observed = try await openSidebarEntryWithoutOriginalAccess(file, in: session)
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.id != siblingID && tab.originalSaveBaseline?.version == observed.version)
            let edited = "# か\u{3099}\r\n追記\n末尾\r"
            session.applyCommittedSource(edited, to: tab.id)
            let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
            await queue.waitForCurrentWorker()
            try #require(session.canSaveOriginal == false)
            try #require(try await store.drafts() == [draft])

            let close = try #require(session.prepareTabClose())
            try #require(session.canSaveFromTabClose(close))
            let originalWrite = session.saveAndCloseTab(close)
            #expect(originalWrite == nil, "An unbound original must first ask for a new destination.")
            await originalWrite?.value
            let request = try #require(session.firstSaveRequest)
            try #require(session.prepareFirstSaveDestination(request.id) != nil)
            #expect(request.attempt.documentID == tab.id && request.attempt.draft == draft)
            #expect(request.attempt.priorOriginal?.version == observed.version)
            #expect(session.tabs.selectedID == tab.id)
            let destination = folder.appending(path: "別名.md")
            #expect(FileManager.default.fileExists(atPath: destination.path) == false)
            #expect(try Data(contentsOf: file) == originalBytes)

            switch choice {
            case .newName:
                let savedBytes = bom + Data(edited.utf8)
                await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(droppedURL: destination)) { attempt, url in
                    #expect(try await store.drafts() == [draft])
                    let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
                    #expect(try Data(contentsOf: destination) == savedBytes)
                    #expect(session.tabs.selectedID == tab.id, "Publication alone must not close the tab before receipt acceptance.")
                    return receipt
                }
                #expect(try Data(contentsOf: destination) == savedBytes)
                #expect(session.tabs.tabs.map(\.id) == [siblingID] && session.tabs.selectedID == siblingID)
                #expect(try await store.drafts().isEmpty)
            case .cancelled:
                session.cancelFirstSave(request.id)
                // A stale picker reply cannot publish after cancellation.
                await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(droppedURL: destination))
            case .originalName:
                await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(droppedURL: file))
            }

            #expect(try Data(contentsOf: file) == originalBytes)
            #expect(session.firstSaveRequest == nil && session.pendingDiscard == nil && session.isBusy == false)
            if choice != .newName {
                #expect(FileManager.default.fileExists(atPath: destination.path) == false)
                #expect(session.tabs.tabs.map(\.id) == [siblingID, tab.id] && session.tabs.selectedID == tab.id)
                #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == observed.version)
                #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
                #expect(try await store.drafts() == [draft])
            }
        }
    }

    @Test(arguments: [false, true])
    func batchExitSavesUntitledThenUnboundSidebarDraft(cancelUnboundDestination: Bool) async throws {
        try await withFixture { folder, _ in
            let file = folder.appending(path: "原稿.md")
            let store = DraftRecoveryStore(directory: folder.appending(path: ".recovery"))
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let untitledID = try #require(session.tabs.selectedID)
            let observed = try await openSidebarEntryWithoutOriginalAccess(file, in: session)
            let unbound = try #require(session.tabs.selectedTab)
            try #require(unbound.id != untitledID && unbound.originalSaveBaseline?.version == observed.version)
            let unboundSource = "編集した原稿\r\n"
            session.applyCommittedSource(unboundSource, to: unbound.id)
            let unboundDraft = try #require(session.tabs.recoveryDraft(for: unbound.id))
            try #require(session.canSaveOriginal == false)
            session.selectTab(untitledID)
            try #require(session.tabs.selectedID == untitledID)
            let untitledSource = "未命名の原稿\r\n"
            session.applyCommittedSource(untitledSource, to: untitledID)
            let untitledDraft = try #require(session.tabs.recoveryDraft(for: untitledID))
            await queue.waitForCurrentWorker()
            let targets = try #require(session.exitSaveTargets)
            #expect(targets.map(\.id) == [untitledID, unbound.id])
            #expect(targets.map(\.revision) == [untitledDraft.revision, unboundDraft.revision])

            var replies: [Bool] = []
            let task = session.saveDraftsBeforeExit(targets) { replies.append($0) }
            #expect(task == nil, "The batch should wait for the first destination, not start an original writer.")
            await task?.value
            let first = try #require(session.firstSaveRequest)
            try #require(first.attempt.documentID == untitledID && first.attempt.priorOriginal == nil)
            try #require(session.prepareFirstSaveDestination(first.id) != nil)
            #expect(replies.isEmpty)
            let firstDestination = folder.appending(path: "未命名から保存.md")
            await session.writeRequestedFirstSave(first.id, to: SelectedOpenAccess(droppedURL: firstDestination))

            #expect(replies.isEmpty, "Saving the untitled draft must not finish the batch.")
            #expect(try Data(contentsOf: firstDestination) == Data(untitledSource.utf8))
            let second = try #require(session.firstSaveRequest)
            try #require(second.attempt.documentID == unbound.id && second.attempt.draft == unboundDraft)
            try #require(session.prepareFirstSaveDestination(second.id) != nil)
            #expect(second.attempt.priorOriginal?.version == observed.version)
            #expect(session.tabs.selectedID == unbound.id)
            let secondDestination = folder.appending(path: "原稿の別名.md")
            #expect(FileManager.default.fileExists(atPath: secondDestination.path) == false)

            if cancelUnboundDestination {
                session.cancelFirstSave(second.id)
                await session.writeRequestedFirstSave(second.id, to: SelectedOpenAccess(droppedURL: secondDestination))
                #expect(FileManager.default.fileExists(atPath: secondDestination.path) == false)
                #expect(session.tabs.selectedID == unbound.id)
                #expect(session.tabs.recoveryDraft(for: unbound.id) == unboundDraft)
            } else {
                await session.writeRequestedFirstSave(second.id, to: SelectedOpenAccess(droppedURL: secondDestination)) { attempt, url in
                    let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: url)
                    #expect(replies.isEmpty, "The exit callback must wait for the session to accept the second receipt.")
                    return receipt
                }
                #expect(try Data(contentsOf: secondDestination) == Data(unboundSource.utf8))
                #expect(session.tabs.selectedID == untitledID, "A successful batch restores the working tab selection.")
                #expect(session.tabs.recoveryDraft(for: unbound.id) == nil)
            }

            #expect(replies == [cancelUnboundDestination == false])
            #expect(session.tabs.tabs.map(\.id) == [untitledID, unbound.id])
            #expect(session.tabs.recoveryDraft(for: untitledID) == nil)
            #expect(try Data(contentsOf: file) == observed.originalBytes)
            #expect(try Data(contentsOf: firstDestination) == Data(untitledSource.utf8))
            await queue.waitForCurrentWorker()
            #expect(try await store.drafts() == (cancelUnboundDestination ? [unboundDraft] : []))
            #expect(session.firstSaveRequest == nil && session.isBusy == false)
        }
    }

    private func openSidebarEntryWithoutOriginalAccess(_ file: URL, in session: WorkspaceSession) async throws -> SelectedTextFile {
        let folder = file.deletingLastPathComponent()
        let catalog = try await SelectedFolderCatalog.read(from: folder)
        let entry = try #require(catalog.entries.first { $0.name == file.lastPathComponent })
        let observed = try await catalog.readEntry(entry.id, from: folder)
        session.workspaceDocumentsLayoutChanged(width: 900)
        let presentationID = try #require(session.workspaceDocumentsPresentationID)
        session.requestFolderCatalog(in: .sidebar)
        let reportID = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(reportID) { catalog }
        try #require(session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id))
        let opening = try #require(session.folderEntryOpening)
        try #require(opening.forEditing && opening.hasStarted == false)
        session.startOpeningFolderEntry(opening.id)
        await session.readPreparedFolderEntry(opening.id) { _ in
            // The read was verified, but no folder grant survives this result.
            .init(file: observed, folderAccess: nil)
        }
        #expect(session.fileNotice == nil)
        let id = try #require(session.tabs.selectedID)
        #expect(session.unboundOriginalCode(for: id) == "F02")
        return observed
    }

    @Test
    func sidebarChildUsesTheRetainedRootSelectionForEditing() async throws {
        try await withFixture { root, _ in
            let child = root.appending(path: "章.rtfd", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let file = child.appending(path: "本文")
            let original = Data("子の原稿\r\n".utf8)
            try original.write(to: file, options: .withoutOverwriting)
            let other = child.appending(path: "補足.txt")
            let otherBytes = Data("変更しない\n".utf8)
            try otherBytes.write(to: other, options: .withoutOverwriting)
            let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: root.appending(path: ".recovery")))
            let session = WorkspaceSession(source: "元のタブ", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            let rootReport = try await selectSidebarRoot(root, in: session)
            let row = try #require(rootReport.catalog.subfolders.first { $0.name == child.lastPathComponent })
            try #require(session.requestSidebarSubfolder(reportID: rootReport.id, childID: row.id))
            let childID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(childID) {
                Issue.record("A retained root selection must list the validated child directly.")
                return nil
            }
            let report = try #require(session.sidebarFolderCatalog)
            try #require(report.id == childID)
            #expect(Set(report.catalog.names) == ["補足.txt", "本文"])
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            let entry = try #require(report.catalog.entries.first { $0.name == file.lastPathComponent })
            try #require(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentation, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            #expect(opening.hasStarted, "A retained root selection must open the child row directly.")
            await session.readPreparedFolderEntry(opening.id) { _ in
                Issue.record("Opening a file below the retained root must not request another selection.")
                return nil
            }

            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.id != draftID)
            #expect(tab.document.source == "子の原稿\r\n")
            #expect(tab.isReadOnly == false)
            let edit = "子の原稿を編集\r\n"
            session.applyCommittedSource(edit, to: tab.id)
            await queue.waitForCurrentWorker()
            #expect(session.canSaveOriginal)
            await (try #require(session.requestOriginalSave())).value
            #expect(try Data(contentsOf: file) == Data(edit.utf8))
            #expect(try Data(contentsOf: other) == otherBytes)
            session.prepareTabClose()
            #expect(session.tabs.tabs.map(\.id) == [draftID])
        }
    }

    @Test
    func nestedSidebarFoldersUseTheRetainedRootSelection() async throws {
        try await withFixture { root, _ in
            let chapter = root.appending(path: "章", directoryHint: .isDirectory)
            let section = chapter.appending(path: "節", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: section, withIntermediateDirectories: true)
            let file = section.appending(path: "本文.md")
            try Data("節の原稿\r\n".utf8).write(to: file, options: .withoutOverwriting)

            let session = WorkspaceSession(source: "元のタブ")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            let rootReport = try await selectSidebarRoot(root, in: session)
            let chapterRow = try #require(rootReport.catalog.subfolders.first { $0.name == "章" })
            try #require(session.requestSidebarSubfolder(reportID: rootReport.id, childID: chapterRow.id))
            let chapterID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(chapterID) {
                Issue.record("The retained root must list the first child directly.")
                return nil
            }
            let chapterReport = try #require(session.sidebarFolderCatalog)
            let sectionRow = try #require(chapterReport.catalog.subfolders.first { $0.name == "節" })
            try #require(session.requestSidebarSubfolder(reportID: chapterReport.id, childID: sectionRow.id))
            let sectionID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(sectionID) {
                Issue.record("The retained root must list the nested child directly.")
                return nil
            }
            let sectionReport = try #require(session.sidebarFolderCatalog)
            #expect(sectionReport.catalog.entries.map(\.name) == ["本文.md"])

            let presentation = try #require(session.workspaceDocumentsPresentationID)
            let entry = try #require(sectionReport.catalog.entries.first)
            try #require(session.prepareSidebarFolderEntry(reportID: sectionReport.id,
                                                           presentationID: presentation, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            #expect(opening.hasStarted)
            await session.readPreparedFolderEntry(opening.id) { _ in
                Issue.record("Opening a file two levels down must not request another selection.")
                return nil
            }
            #expect(session.tabs.selectedTab?.document.source == "節の原稿\r\n")
            #expect(session.tabs.selectedTab?.id != draftID)

            try #require(session.requestSidebarRefresh(reportID: sectionReport.id))
            let refreshID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(refreshID) {
                Issue.record("Refreshing a nested child must reuse the retained root.")
                return nil
            }
            #expect(session.sidebarFolderCatalog?.id == refreshID)
            #expect(session.sidebarFolderCatalog?.catalog.entries.map(\.name) == ["本文.md"])
            session.returnToSidebarParent(from: refreshID)
            #expect(session.sidebarFolderCatalog?.catalog.folderName == "章")
            #expect(session.tabs.selectedTab?.document.source == "節の原稿\r\n")
        }
    }

    @Test(arguments: [false, true])
    func verifiedSaveRefreshesTheOpenSidebarList(_ inChildFolder: Bool) async throws {
        try await withFixture { root, _ in
            let folder = inChildFolder ? root.appending(path: "章", directoryHint: .isDirectory) : root
            if inChildFolder {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let original = folder.appending(path: "開いた原稿.md")
            let sibling = folder.appending(path: "次の原稿.txt")
            let siblingSource = "次に開く原稿\r\n"
            try Data("保存する前\r\n".utf8).write(to: original, options: .withoutOverwriting)
            try Data(siblingSource.utf8).write(to: sibling, options: .withoutOverwriting)
            let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: root.appending(path: ".recovery")))
            let session = WorkspaceSession(source: "初稿", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            let rootReport = try await selectSidebarRoot(root, in: session)
            if inChildFolder {
                let row = try #require(rootReport.catalog.subfolders.first { $0.name == folder.lastPathComponent })
                try #require(session.requestSidebarSubfolder(reportID: rootReport.id, childID: row.id))
                let childID = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(childID) {
                    Issue.record("The retained root must list the child directly.")
                    return nil
                }
                try #require(session.sidebarFolderCatalog?.id == childID)
            }
            let report = try #require(session.sidebarFolderCatalog)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            @MainActor func openRow(_ report: WorkspaceSession.FolderCatalogReport, name: String) async throws {
                let entry = try #require(report.catalog.entries.first { $0.name == name })
                try #require(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentation, entryID: entry.id))
                let opening = try #require(session.folderEntryOpening)
                #expect(opening.hasStarted, "The retained root must open the row directly.")
                await session.readPreparedFolderEntry(opening.id) { _ in
                    Issue.record("The retained root must not require another folder selection.")
                    return nil
                }
            }

            try await openRow(report, name: original.lastPathComponent)
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.id != draftID && tab.isReadOnly == false)
            let edited = "原本に保存した本文\r\n"
            session.applyCommittedSource(edited, to: tab.id)
            await queue.waitForCurrentWorker()
            await (try #require(session.requestOriginalSave())).value
            try #require(try Data(contentsOf: original) == Data(edited.utf8))
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == Data(edited.utf8))
            #expect(session.folderCatalogRequest == nil)

            let refreshed = try #require(session.sidebarFolderCatalog)
            try #require(refreshed.id != report.id)
            #expect(refreshed.catalog.names == report.catalog.names)
            let oldSibling = try #require(report.catalog.entries.first { $0.name == sibling.lastPathComponent })
            #expect(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentation, entryID: oldSibling.id) == false)
            try await openRow(refreshed, name: sibling.lastPathComponent)
            let next = try #require(session.tabs.selectedTab)
            #expect(next.id != tab.id && next.id != draftID)
            #expect(next.document.source == siblingSource)
            #expect(session.tabs.tabs.map(\.id) == [draftID, tab.id, next.id])
        }
    }

    @Test(arguments: [false, true])
    func verifiedSaveAsRefreshesTheOpenSidebarList(_ inChildFolder: Bool) async throws {
        try await withFixture { parent, _ in
            let root = parent.appending(path: "workspace", directoryHint: .isDirectory)
            let folder = inChildFolder ? root.appending(path: "章", directoryHint: .isDirectory) : root
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let original = folder.appending(path: "原稿.md")
            let destination = folder.appending(path: "別名の原稿.md")
            let originalSource = "# 保存前の原稿\r\n"
            let originalBytes = Data(originalSource.utf8)
            try originalBytes.write(to: original, options: .withoutOverwriting)

            let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: parent.appending(path: ".recovery")))
            let session = WorkspaceSession(source: "", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let rootReport = try await selectSidebarRoot(root, in: session)
            if inChildFolder {
                let row = try #require(rootReport.catalog.subfolders.first { $0.name == folder.lastPathComponent })
                try #require(session.requestSidebarSubfolder(reportID: rootReport.id, childID: row.id))
                let childID = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(childID) {
                    Issue.record("The retained root must list the child without another selection.")
                    return nil
                }
                try #require(session.sidebarFolderCatalog?.id == childID)
            }
            let initial = try #require(session.sidebarFolderCatalog)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(initial.catalog.names == [original.lastPathComponent])
            @MainActor func openOriginalRow(_ report: WorkspaceSession.FolderCatalogReport) async throws {
                let row = try #require(report.catalog.entries.first { $0.name == original.lastPathComponent })
                try #require(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentation, entryID: row.id))
                let opening = try #require(session.folderEntryOpening)
                try #require(opening.hasStarted)
                await session.readPreparedFolderEntry(opening.id) { _ in
                    Issue.record("Opening the original row must reuse the retained folder selection.")
                    return nil
                }
            }

            try await openOriginalRow(initial)
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.originalSaveBaseline?.originalBytes == originalBytes)
            let edited = originalSource + "別名で保存する追記\r\n"
            let savedBytes = Data(edited.utf8)
            session.applyCommittedSource(edited, to: tab.id)
            let saveID = try #require(session.requestSaveAs())
            await session.writeRequestedFirstSave(saveID, to: SelectedOpenAccess(url: destination, needsStop: false))

            try #require(try Data(contentsOf: destination) == savedBytes)
            #expect(try Data(contentsOf: original) == originalBytes)
            let saved = try #require(session.tabs.selectedTab)
            try #require(saved.id == tab.id && saved.originalSaveBaseline?.name == destination.lastPathComponent)
            #expect(session.folderCatalogRequest == nil)

            let refreshed = try #require(session.sidebarFolderCatalog)
            #expect(refreshed.catalog.names.contains(destination.lastPathComponent))
            #expect(refreshed.id != initial.id)
            try await openOriginalRow(refreshed)
            let reopened = try #require(session.tabs.selectedTab)
            #expect(reopened.id != saved.id)
            #expect(reopened.document.source == originalSource)
            #expect(reopened.originalSaveBaseline?.originalBytes == originalBytes)
            #expect(session.tabs.tabs.first { $0.id == saved.id }?.originalSaveBaseline?.originalBytes == savedBytes)

            session.selectTab(saved.id)
            try #require(session.tabs.selectedID == saved.id)
            let nextSource = edited + "同じ保存先への追記\r\n"
            let nextBytes = Data(nextSource.utf8)
            session.applyCommittedSource(nextSource, to: saved.id)
            await (try #require(session.requestOriginalSave())).value
            try #require(try Data(contentsOf: destination) == nextBytes)
            #expect(try Data(contentsOf: original) == originalBytes)
            let nextBaseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
            try #require(nextBaseline.originalBytes == nextBytes)

            let nextReport = try #require(session.sidebarFolderCatalog)
            try #require(nextReport.id != refreshed.id, "Saving again to the new name must refresh the same sidebar.")
            #expect(nextReport.catalog.names == refreshed.catalog.names)
            let newRow = try #require(nextReport.catalog.entries.first { $0.name == destination.lastPathComponent })
            let listed = try await nextReport.catalog.readEntry(newRow.id, from: folder)
            #expect(listed.version == nextBaseline.version)
            #expect(listed.originalBytes == nextBytes)
        }
    }

    @Test func independentListStaysReadOnlyEvenWithRecoveryAndASelectedFolder() async throws {
        try await withFixture { folder, catalog in
            let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: folder.appending(path: ".recovery")))
            let session = WorkspaceSession(source: "元のタブ", recovery: queue)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            session.requestFolderCatalog()
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            let entry = try #require(catalog.entries.first { $0.name == "原稿.md" })
            try #require(session.prepareFolderEntry(reportID: reportID, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            session.startOpeningFolderEntry(opening.id)
            weak var selection: SelectedOpenAccess?
            await session.readPreparedFolderEntry(opening.id) { opening in
                let access = SelectedOpenAccess(droppedURL: folder)
                selection = access
                let file = try await opening.catalog.readEntry(opening.entry.id, from: access.url)
                return .init(file: file, folderAccess: access)
            }

            let tab = try #require(session.tabs.selectedTab)
            #expect(tab.id != draftID && tab.document.source == "# 原稿\r\n")
            #expect(tab.isReadOnly && tab.originalSaveBaseline == nil)
            #expect(session.requestOriginalSave() == nil)
            #expect(selection == nil)
        }
    }

    @Test func sidebarRenameUsesTheRetainedRootAndReplacesOnlyTheReport() async throws {
        try await withFixture { root, _ in
            let source = root.appending(path: "原稿.md")
            let name = "改名後.md"
            let destination = root.appending(path: name)
            let bytes = try Data(contentsOf: source)
            let session = WorkspaceSession(source: "初稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存の原稿\r\n", to: draftID)
            let drafts = session.tabs.recoveryDrafts
            try #require(drafts.count == 1)
            let report = try await selectSidebarRoot(root, in: session)
            let entry = try #require(report.catalog.entries.first { $0.name == "原稿.md" })
            let previousPresentation = try #require(session.workspaceDocumentsPresentationID)
            session.workspaceDocumentsLayoutChanged(width: 639)
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(presentation != previousPresentation)

            #expect(session.requestSidebarRename(reportID: report.id, presentationID: previousPresentation, entryID: entry.id, name: name) == false)
            #expect(session.requestSidebarRename(reportID: report.id, presentationID: presentation, entryID: entry.id, name: "../範囲外.md") == false)
            try #require(session.requestSidebarRename(reportID: report.id, presentationID: presentation, entryID: entry.id, name: name))
            let request = try #require(session.folderCatalogRequest)
            await session.renameSidebarEntry(request)

            #expect(FileManager.default.fileExists(atPath: source.path) == false)
            #expect(try Data(contentsOf: destination) == bytes)
            let updated = try #require(session.sidebarFolderCatalog)
            #expect(updated.id != report.id)
            #expect(Set(updated.catalog.names) == [name, "補足.txt"])
            let renamedEntry = try #require(updated.catalog.entries.first { $0.name == name })
            #expect(session.requestSidebarRename(reportID: report.id, presentationID: presentation, entryID: renamedEntry.id, name: "次.md") == false)
            #expect(session.requestSidebarRename(reportID: updated.id, presentationID: presentation, entryID: entry.id, name: "次.md") == false)
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            #expect(session.tabs.tabs.map(\.id) == [draftID] && session.tabs.selectedID == draftID)
            #expect(session.tabs.recoveryDrafts == drafts)
        }
    }

    enum ChildRenameSelection: CaseIterable, Sendable {
        case retainedRoot, selectedParent, wrongParent, cancelled, paneRetired, composing
    }

    @Test(arguments: ChildRenameSelection.allCases)
    func sidebarChildRenameUsesOnlyTheListedParentAndKeepsTheDraft(_ selection: ChildRenameSelection) async throws {
        try await withFixture { root, _ in
            let parent = selection == .retainedRoot ? root : root.appending(path: "部", directoryHint: .isDirectory)
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let original = child.appending(path: "章の原稿.md")
            let name = "改名後.md"
            let destination = child.appending(path: name)
            let bytes = Data("# 章\r\n".utf8)
            try bytes.write(to: original)
            let session = WorkspaceSession(source: "初稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存の本文", to: draftID)
            let recovery = session.tabs.recoveryDrafts
            let rootReport = try await selectSidebarRoot(root, in: session)
            if selection == .retainedRoot {
                // A child refresh replaces the parent's report ID, not its manuscript listing.
                let rootEntry = try #require(rootReport.catalog.entries.first { $0.name == "原稿.md" })
                let presentation = try #require(session.workspaceDocumentsPresentationID)
                try #require(session.requestSidebarRename(reportID: rootReport.id, presentationID: presentation,
                                                          entryID: rootEntry.id, name: "未確認.md"))
                let request = try #require(session.folderCatalogRequest)
                await session.renameSidebarEntry(request, using: { _, _, _, _, _ in .unconfirmed })
            } else {
                let row = try #require(rootReport.catalog.subfolders.first { $0.name == "部" })
                try #require(session.requestSidebarSubfolder(reportID: rootReport.id, childID: row.id))
                let id = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(id) { try await rootReport.catalog.readSubfolder(row.id, from: root) }
            }
            let parentReport = try #require(session.sidebarFolderCatalog)
            let row = try #require(parentReport.catalog.subfolders.first { $0.name == "章" })
            try #require(session.requestSidebarSubfolder(reportID: parentReport.id, childID: row.id))
            let childID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(childID) { try await parentReport.catalog.readSubfolder(row.id, from: parent) }
            let childReport = try #require(session.sidebarFolderCatalog)
            let entry = try #require(childReport.catalog.entries.first)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(session.requestSidebarRename(reportID: childReport.id, presentationID: presentation,
                                                      entryID: entry.id, name: name))
            let request = try #require(session.folderCatalogRequest)
            await session.renameSidebarEntry(request, chooseParent: {
                switch selection {
                case .retainedRoot:
                    Issue.record("An immediate child must reuse its explicitly selected parent.")
                    return nil
                case .selectedParent: return SelectedOpenAccess(droppedURL: parent)
                case .wrongParent: return SelectedOpenAccess(droppedURL: root)
                case .cancelled: return nil
                case .paneRetired:
                    session.workspaceDocumentsLayoutChanged(width: 639)
                    session.workspaceDocumentsLayoutChanged(width: 900)
                    return SelectedOpenAccess(droppedURL: parent)
                case .composing:
                    session.tabs.setComposing(true, in: draftID)
                    return SelectedOpenAccess(droppedURL: parent)
                }
            })
            if selection == .composing { session.tabs.setComposing(false, in: draftID) }

            #expect(!session.isBusy && session.folderCatalogRequest == nil)
            #expect(session.tabs.selectedID == draftID && session.tabs.recoveryDrafts == recovery)
            if selection == .retainedRoot || selection == .selectedParent {
                #expect(!FileManager.default.fileExists(atPath: original.path))
                #expect(try Data(contentsOf: destination) == bytes)
                let updated = try #require(session.sidebarFolderCatalog)
                #expect(updated.id == request && updated.catalog.names == [name])
                session.returnToSidebarParent(from: updated.id)
                let updatedParent = try #require(session.sidebarFolderCatalog)
                #expect(updatedParent.id != parentReport.id)
                if selection == .retainedRoot {
                    let rootEntry = try #require(updatedParent.catalog.entries.first { $0.name == "原稿.md" })
                    #expect(!session.canOfferSidebarRename(reportID: updatedParent.id, presentationID: presentation, entry: rootEntry))
                }
                try #require(session.requestSidebarSubfolder(reportID: updatedParent.id, childID: row.id))
                let reopen = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(reopen) { try await updatedParent.catalog.readSubfolder(row.id, from: parent) }
                #expect(session.sidebarFolderCatalog?.catalog.names == [name])
            } else {
                #expect(try Data(contentsOf: original) == bytes)
                #expect(!FileManager.default.fileExists(atPath: destination.path))
                #expect(session.sidebarFolderCatalog?.id == childReport.id)
            }
        }
    }

    enum RenameTabMatch: CaseIterable, Sendable {
        case readOnlyIdentity, editableIdentity, editableSourceName, editableDestinationName
    }

    @Test(arguments: RenameTabMatch.allCases)
    func sidebarRenameRefusesAnOpenTabMatchingTheSourceOrAnEditablePath(_ match: RenameTabMatch) async throws {
        try await withFixture { root, _ in
            let source = root.appending(path: "Note.md")
            let destination = root.appending(path: "Renamed.md")
            let parked = root.appending(path: "old-original.md")
            let openName = switch match {
            case .readOnlyIdentity, .editableIdentity: "other-name.md"
            case .editableSourceName: "NOTE.md"
            case .editableDestinationName: "RENAMED.md"
            }
            let openURL = root.appending(path: openName)
            try FileManager.default.moveItem(at: root.appending(path: "原稿.md"), to: openURL)
            let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: root.appending(path: "recovery")))
            let session = WorkspaceSession(source: "初稿", recovery: recovery)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            if match == .readOnlyIdentity {
                session.requestOpen()
                let request = try #require(session.openRequest)
                await session.openSelectedFile(request) { _ in try await SelectedTextFile.read(from: openURL) }
            } else {
                try #require(session.requestDroppedFile(openURL, from: draftID))
                let request = try #require(session.openRequest)
                await session.readDroppedFile(request)
            }
            let opened = try #require(session.tabs.selectedTab)
            try #require(opened.id != draftID)
            try #require(opened.isReadOnly == (match == .readOnlyIdentity))
            let openedFile = try #require(opened.selectedFile ?? opened.originalSaveBaseline)
            switch match {
            case .readOnlyIdentity, .editableIdentity:
                try FileManager.default.moveItem(at: openURL, to: source)
            case .editableSourceName, .editableDestinationName:
                // The editable tab retains an old path, but its observed file is no longer there.
                try FileManager.default.moveItem(at: openURL, to: parked)
                try Data("different file\r\n".utf8).write(to: source)
            }
            let originalBytes = try Data(contentsOf: source)
            let report = try await selectSidebarRoot(root, in: session)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            let entry = try #require(report.catalog.entries.first { $0.name == source.lastPathComponent })
            let identityMatches = match == .readOnlyIdentity || match == .editableIdentity
            try #require(entry.identifiesSameFile(as: openedFile) == identityMatches)
            if opened.isReadOnly == false {
                let edit = session.tabs.applyCommittedSource("未保存の編集\r\n", to: opened.id)
                try #require(edit != nil)
            }
            let drafts = session.tabs.recoveryDrafts
            let openDocument = session.tabs.selectedTab?.document.source

            #expect(session.requestSidebarRename(reportID: report.id, presentationID: presentation, entryID: entry.id, name: destination.lastPathComponent) == false)
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            #expect(try Data(contentsOf: source) == originalBytes)
            #expect(FileManager.default.fileExists(atPath: destination.path) == false)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            #expect(session.tabs.tabs.map(\.id) == [draftID, opened.id] && session.tabs.selectedID == opened.id)
            #expect(session.tabs.selectedTab?.document.source == openDocument && session.tabs.recoveryDrafts == drafts)
        }
    }

    @Test func sidebarRenameDoesNotReenterOrAllowRetryUntilAnUnconfirmedReportIsRefreshed() async throws {
        try await withFixture { root, _ in
            let session = WorkspaceSession(source: "初稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let report = try await selectSidebarRoot(root, in: session)
            let entry = try #require(report.catalog.entries.first { $0.name == "原稿.md" })
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            let name = "改名後.md"
            try #require(session.requestSidebarRename(reportID: report.id, presentationID: presentation, entryID: entry.id, name: name))
            let request = try #require(session.folderCatalogRequest)
            await session.renameSidebarEntry(request, using: { catalog, _, id, name, url in
                #expect(session.isBusy)
                #expect(session.requestSidebarRefresh(reportID: report.id) == false)
                await session.renameSidebarEntry(request, using: { _, _, _, _, _ in
                    Issue.record("A running rename must not invoke another writer.")
                    return .unconfirmed
                })
                let outcome = try await catalog.renameEntry(id, to: name, in: url)
                try #require(outcome == .renamed)
                return .unconfirmed
            })

            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            #expect(session.fileNotice != nil)
            let otherEntry = try #require(report.catalog.entries.first { $0.name == "補足.txt" })
            #expect(session.requestSidebarRename(reportID: report.id, presentationID: presentation, entryID: otherEntry.id, name: "次.txt") == false)
            #expect(try Data(contentsOf: root.appending(path: name)) == Data("# 原稿\r\n".utf8))
            #expect(FileManager.default.fileExists(atPath: root.appending(path: entry.name).path) == false)

            try #require(session.requestSidebarRefresh(reportID: report.id))
            let refresh = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(refresh) {
                Issue.record("Refreshing after an unconfirmed rename must still use the retained root.")
                return nil
            }
            let updated = try #require(session.sidebarFolderCatalog)
            #expect(updated.id == refresh)
            let renamed = try #require(updated.catalog.entries.first { $0.name == name })
            #expect(session.requestSidebarRename(reportID: report.id, presentationID: presentation, entryID: renamed.id, name: "次.md") == false)
            #expect(session.requestSidebarRename(reportID: updated.id, presentationID: presentation, entryID: renamed.id, name: "次.md"))
        }
    }

    @Test(arguments: [false, true])
    func sidebarRenameRechecksInputAndVisibilityBeforeCallingWriter(_ startsComposition: Bool) async throws {
        try await withFixture { root, _ in
            let session = WorkspaceSession(source: "未保存の原稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let report = try await selectSidebarRoot(root, in: session)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            let entry = try #require(report.catalog.entries.first { $0.name == "原稿.md" })
            try #require(session.requestSidebarRename(reportID: report.id, presentationID: presentation,
                                                        entryID: entry.id, name: "改名後.md"))
            let request = try #require(session.folderCatalogRequest)
            if startsComposition {
                let selectedID = try #require(session.tabs.selectedID)
                session.tabs.setComposing(true, in: selectedID)
            } else {
                session.workspaceDocumentsLayoutChanged(width: 639)
                session.workspaceDocumentsLayoutChanged(width: 900)
            }
            await session.renameSidebarEntry(request, using: { _, _, _, _, _ in
                Issue.record("A retired presentation or unconfirmed input must not reach the writer.")
                return .unconfirmed
            })
            #expect(session.folderCatalogRequest == nil && !session.isBusy)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            #expect(try Data(contentsOf: root.appending(path: entry.name)) == Data("# 原稿\r\n".utf8))
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "改名後.md").path))
        }
    }

    @Test func sidebarTrashConsentCanOnlyBeUsedOnceForItsRequest() async throws {
        try await withFixture { root, _ in
            let source = root.appending(path: "原稿.md")
            let parked = root.appending(path: ".synthetic-trash.md")
            let bytes = try Data(contentsOf: source)
            let session = WorkspaceSession(source: "初稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存の原稿\r\n", to: draftID)
            let drafts = session.tabs.recoveryDrafts
            try #require(drafts.count == 1)
            let report = try await selectSidebarRoot(root, in: session)
            let entry = try #require(report.catalog.entries.first { $0.name == "原稿.md" })
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(session.canOfferSidebarTrash(reportID: report.id, presentationID: presentation, entry: entry))

            try #require(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id))
            let cancelled = try #require(session.folderCatalogRequest)
            var cancellationPrompts = 0
            await session.trashSidebarEntry(cancelled, confirm: {
                cancellationPrompts += 1
                return false
            }, using: unexpectedSidebarTrash)
            #expect(cancellationPrompts == 1)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            #expect(try Data(contentsOf: source) == bytes)
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)

            try #require(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id))
            let accepted = try #require(session.folderCatalogRequest)
            try #require(cancelled != accepted)
            await session.trashSidebarEntry(cancelled, confirm: unexpectedSidebarTrashConfirmation, using: unexpectedSidebarTrash)
            #expect(session.folderCatalogRequest == accepted)

            var confirmations = 0
            var moves = 0
            await session.trashSidebarEntry(accepted, confirm: {
                confirmations += 1
                #expect(session.folderCatalogRequest == accepted && session.isBusy)
                #expect((try? Data(contentsOf: source)) == bytes)
                #expect(session.requestSidebarRefresh(reportID: report.id) == false)
                #expect(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id) == false)
                await session.trashSidebarEntry(accepted, confirm: unexpectedSidebarTrashConfirmation, using: unexpectedSidebarTrash)
                return true
            }, chooseParent: {
                Issue.record("A root entry must not require a second folder selection.")
                return nil
            }, using: { catalog, parent, id, url in
                moves += 1
                #expect(confirmations == 1)
                #expect(catalog.names == report.catalog.names)
                #expect(parent == nil && id == entry.id && url.path == root.path)
                try FileManager.default.moveItem(at: source, to: parked)
                return .trashed
            })
            await session.trashSidebarEntry(accepted, confirm: unexpectedSidebarTrashConfirmation, using: unexpectedSidebarTrash)

            #expect(confirmations == 1 && moves == 1)
            #expect(FileManager.default.fileExists(atPath: source.path) == false)
            #expect(try Data(contentsOf: parked) == bytes)
            let updated = try #require(session.sidebarFolderCatalog)
            #expect(updated.id != report.id && updated.catalog.names == ["補足.txt"])
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            #expect(session.tabs.tabs.map(\.id) == [draftID] && session.tabs.selectedID == draftID)
            #expect(session.tabs.recoveryDrafts == drafts)
        }
    }

    enum TrashConfirmationChange: CaseIterable, Sendable {
        case composing, paneReopened, windowChangedAndReturned
    }

    @Test(arguments: TrashConfirmationChange.allCases)
    func sidebarTrashRejectsConsentAfterItsContextChanges(_ change: TrashConfirmationChange) async throws {
        try await withFixture { root, _ in
            let session = WorkspaceSession(source: "初稿")
            let (window, view) = try attachNativeEditor(to: session)
            defer { window.close() }
            let otherWindow = makeWindow()
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存の本文", to: draftID)
            let drafts = session.tabs.recoveryDrafts
            let report = try await selectSidebarRoot(root, in: session)
            let entry = try #require(report.catalog.entries.first { $0.name == "原稿.md" })
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id))
            let request = try #require(session.folderCatalogRequest)
            var confirmations = 0

            await session.trashSidebarEntry(request, confirm: {
                confirmations += 1
                switch change {
                case .composing:
                    markText(in: view)
                    #expect(view.hasMarkedText() && session.tabs.isComposing == false)
                case .paneReopened:
                    session.workspaceDocumentsLayoutChanged(width: 639)
                    session.workspaceDocumentsLayoutChanged(width: 900)
                    #expect(session.workspaceDocumentsPresentationID != presentation)
                case .windowChangedAndReturned:
                    session.window = otherWindow
                    session.window = window
                }
                return true
            }, using: unexpectedSidebarTrash)

            #expect(confirmations == 1)
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            #expect(session.tabs.selectedID == draftID && session.tabs.recoveryDrafts == drafts)
            #expect(try Data(contentsOf: root.appending(path: entry.name)) == Data("# 原稿\r\n".utf8))
            if change == .composing {
                #expect(view.hasMarkedText())
                view.unmarkText()
            }
            if change == .paneReopened {
                #expect(session.sidebarFolderCatalog?.id == report.id)
                #expect(session.canOfferSidebarTrash(reportID: report.id, presentationID: presentation, entry: entry) == false)
                #expect(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id) == false)
                let reopenedPresentation = try #require(session.workspaceDocumentsPresentationID)
                #expect(session.canOfferSidebarTrash(reportID: report.id, presentationID: reopenedPresentation, entry: entry))
            }
        }
    }

    @Test(arguments: [false, true])
    func sidebarTrashProtectsAnOriginalOrCopySourceOpenedDuringConfirmation(copySource: Bool) async throws {
        try await withFixture { root, _ in
            let source = root.appending(path: "原稿.md")
            let snapshot = try await SelectedTextFile.read(from: source)
            let session = WorkspaceSession(source: "初稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            let report = try await selectSidebarRoot(root, in: session)
            let entry = try #require(report.catalog.entries.first { $0.name == "原稿.md" })
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id))
            let request = try #require(session.folderCatalogRequest)
            let edited = "未保存の編集\r\n"
            var protectedDrafts: [RecoveryDraft] = []
            var protectedID: UUID?

            await session.trashSidebarEntry(request, confirm: {
                // Seed the model directly to make a matching tab appear while the UI is busy.
                if copySource {
                    guard let readOnlyID = session.tabs.openReadOnly(snapshot),
                          let copyID = session.tabs.makeEditableCopyOfSelection(), session.tabs.select(readOnlyID),
                          session.tabs.requestCloseSelected() == .closed, session.tabs.select(copyID) else {
                        Issue.record("Could not stage a copy without its read-only source tab.")
                        return false
                    }
                    protectedID = copyID
                } else {
                    protectedID = session.tabs.openEditable(snapshot)
                }
                guard let protectedID else {
                    Issue.record("Could not stage the open original.")
                    return false
                }
                session.applyCommittedSource(edited, to: protectedID)
                protectedDrafts = session.tabs.recoveryDrafts
                return true
            }, using: unexpectedSidebarTrash)

            let opened = try #require(protectedID)
            try #require(protectedDrafts.count == 1)
            #expect(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id) == false)
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            #expect(session.tabs.tabs.map(\.id) == [draftID, opened] && session.tabs.selectedID == opened)
            #expect(session.tabs.selectedTab?.document.source == edited && session.tabs.recoveryDrafts == protectedDrafts)
            #expect(try Data(contentsOf: source) == snapshot.originalBytes)
        }
    }

    @Test func sidebarTrashRequiresAnExplicitRefreshAfterAnUnconfirmedMove() async throws {
        try await withFixture { root, _ in
            let session = WorkspaceSession(source: "初稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let report = try await selectSidebarRoot(root, in: session)
            let entry = try #require(report.catalog.entries.first { $0.name == "原稿.md" })
            let otherEntry = try #require(report.catalog.entries.first { $0.name == "補足.txt" })
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: entry.id))
            let request = try #require(session.folderCatalogRequest)
            let source = root.appending(path: entry.name)
            let parked = root.appending(path: ".synthetic-trash.md")
            var moves = 0
            await session.trashSidebarEntry(request, confirm: { true }, using: { _, _, _, _ in
                moves += 1
                try FileManager.default.moveItem(at: source, to: parked)
                return .unconfirmed
            })

            #expect(moves == 1)
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            #expect(session.sidebarFolderCatalog?.id == report.id)
            #expect(session.fileNotice != nil)
            #expect(FileManager.default.fileExists(atPath: source.path) == false)
            #expect(try Data(contentsOf: parked) == Data("# 原稿\r\n".utf8))
            for row in [entry, otherEntry] {
                #expect(session.canOfferSidebarTrash(reportID: report.id, presentationID: presentation, entry: row) == false)
                #expect(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: row.id) == false)
            }

            try #require(session.requestSidebarRefresh(reportID: report.id))
            let refresh = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(refresh) {
                Issue.record("An explicit refresh must reuse the retained root.")
                return nil
            }
            let updated = try #require(session.sidebarFolderCatalog)
            let remaining = try #require(updated.catalog.entries.first)
            #expect(updated.id == refresh && updated.catalog.names == [otherEntry.name])
            #expect(session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: remaining.id) == false)
            #expect(session.canOfferSidebarTrash(reportID: updated.id, presentationID: presentation, entry: remaining))
            #expect(session.requestSidebarTrash(reportID: updated.id, presentationID: presentation, entryID: remaining.id))
        }
    }

    enum TrashParentSelection: CaseIterable, Sendable {
        case retainedRoot, deeperParent, cancelledParent
    }

    @Test(arguments: TrashParentSelection.allCases)
    func sidebarTrashUsesOnlyTheSelectedImmediateParent(_ selection: TrashParentSelection) async throws {
        try await withFixture { root, _ in
            let parent = selection == .retainedRoot ? root : root.appending(path: "部", directoryHint: .isDirectory)
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let source = child.appending(path: "章の原稿.md")
            let parked = child.appending(path: ".synthetic-trash.md")
            let bytes = Data("# 章\r\n".utf8)
            try bytes.write(to: source)
            let session = WorkspaceSession(source: "初稿")
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let rootReport = try await selectSidebarRoot(root, in: session)
            if selection != .retainedRoot {
                let deeper = try #require(rootReport.catalog.subfolders.first { $0.name == "部" })
                try #require(session.requestSidebarSubfolder(reportID: rootReport.id, childID: deeper.id))
                let id = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(id) { try await rootReport.catalog.readSubfolder(deeper.id, from: root) }
            }
            let parentReport = try #require(session.sidebarFolderCatalog)
            let childRow = try #require(parentReport.catalog.subfolders.first { $0.name == "章" })
            try #require(session.requestSidebarSubfolder(reportID: parentReport.id, childID: childRow.id))
            let childID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(childID) { try await parentReport.catalog.readSubfolder(childRow.id, from: parent) }
            let childReport = try #require(session.sidebarFolderCatalog)
            let entry = try #require(childReport.catalog.entries.first)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(session.requestSidebarTrash(reportID: childReport.id, presentationID: presentation, entryID: entry.id))
            let request = try #require(session.folderCatalogRequest)
            var parentSelections = 0
            var moves = 0
            await session.trashSidebarEntry(request, confirm: { true }, chooseParent: {
                parentSelections += 1
                return selection == .deeperParent ? SelectedOpenAccess(droppedURL: parent) : nil
            }, using: { catalog, listedParent, id, url in
                moves += 1
                #expect(url.path == parent.path)
                #expect(id == entry.id && catalog.names == [source.lastPathComponent])
                #expect(listedParent?.subfolders.map(\.id).contains(childRow.id) == true)
                try FileManager.default.moveItem(at: source, to: parked)
                return .trashed
            })

            #expect(parentSelections == (selection == .retainedRoot ? 0 : 1))
            #expect(session.folderCatalogRequest == nil && session.isBusy == false)
            if selection == .cancelledParent {
                #expect(moves == 0)
                #expect(try Data(contentsOf: source) == bytes)
                #expect(session.sidebarFolderCatalog?.id == childReport.id)
            } else {
                #expect(moves == 1)
                #expect(FileManager.default.fileExists(atPath: source.path) == false)
                #expect(try Data(contentsOf: parked) == bytes)
                let updatedChild = try #require(session.sidebarFolderCatalog)
                #expect(updatedChild.id != childReport.id && updatedChild.catalog.names.isEmpty)
                session.returnToSidebarParent(from: updatedChild.id)
                let updatedParent = try #require(session.sidebarFolderCatalog)
                #expect(updatedParent.id != parentReport.id && updatedParent.catalog.names == parentReport.catalog.names)
                try #require(session.requestSidebarSubfolder(reportID: updatedParent.id, childID: childRow.id))
                let reopened = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(reopened) { try await updatedParent.catalog.readSubfolder(childRow.id, from: parent) }
                #expect(session.sidebarFolderCatalog?.id == reopened && session.sidebarFolderCatalog?.catalog.names.isEmpty == true)
            }
        }
    }

    private func unexpectedSidebarTrashConfirmation() async -> Bool {
        Issue.record("A stale or active request must not start another confirmation.")
        return false
    }

    private func unexpectedSidebarTrash(
        _ folder: SelectedFolderCatalog, _ parent: SelectedFolderCatalog?, _ entryID: Data, _ url: URL
    ) async throws -> SelectedFolderCatalog.TrashOutcome {
        Issue.record("A declined, stale, or protected request must not reach the Trash operation.")
        return .unconfirmed
    }

    private func selectSidebarRoot(_ root: URL, in session: WorkspaceSession) async throws -> WorkspaceSession.FolderCatalogReport {
        session.workspaceDocumentsLayoutChanged(width: 900)
        session.requestFolderCatalog(in: .sidebar)
        let id = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(id, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) {
            Issue.record("The sidebar must list the explicitly selected root.")
            return nil
        }
        let report = try #require(session.sidebarFolderCatalog)
        try #require(report.id == id)
        return report
    }

    @Test func aChangedRootDoesNotFallBackToOpeningItsReplacement() async throws {
        try await withFixture { folder, _ in
            let root = folder.appending(path: "selected", directoryHint: .isDirectory)
            let moved = folder.appending(path: "old", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data("original".utf8).write(to: root.appending(path: "note.md"))
            let session = WorkspaceSession(source: "未保存の原稿")
            let window = makeWindow()
            session.window = window
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let selectionID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(selectionID, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }
            let report = try #require(session.sidebarFolderCatalog)
            let entry = try #require(report.catalog.entries.first)

            try FileManager.default.moveItem(at: root, to: moved)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data("different file".utf8).write(to: root.appending(path: "note.md"))
            #expect(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentationID, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            await session.readPreparedFolderEntry(opening.id) { _ in
                Issue.record("An identity mismatch must not fall back to another picker.")
                return nil
            }
            #expect(session.tabs.tabs.count == 1)
            #expect(session.fileNotice != nil)
            #expect(session.sidebarFolderCatalog?.id == report.id)
        }
    }

    @Test func aRootSelectionCannotSurviveItsWindowChangingAndReturning() async throws {
        try await withFixture { folder, _ in
            let session = WorkspaceSession(source: "")
            let first = makeWindow()
            let second = makeWindow()
            session.window = first
            session.requestFolderCatalog(in: .sidebar)
            let stale = try #require(session.folderCatalogRequest)
            weak var selection: SelectedOpenAccess?
            await session.readFolderCatalog(stale, chooseSidebarRoot: {
                let access = SelectedOpenAccess(droppedURL: folder)
                selection = access
                session.window = second
                session.window = first
                return access
            }) { nil }
            #expect(session.sidebarFolderCatalog == nil)
            #expect(selection == nil)

            session.requestFolderCatalog(in: .sidebar)
            let current = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(current, chooseSidebarRoot: {
                let access = SelectedOpenAccess(droppedURL: folder)
                selection = access
                return access
            }) { nil }
            #expect(session.sidebarFolderCatalog?.id == current)
            #expect(selection != nil)
            session.window = nil
            #expect(session.sidebarFolderCatalog == nil)
            #expect(selection == nil)
        }
    }

    private func makeWindow() -> NSWindow {
        _ = NSApplication.shared
        return NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                        styleMask: [.titled], backing: .buffered, defer: false)
    }

    @Test func localizesOnlyTheFallbackForAnUnsafeFolderName() async throws {
        try await withFixture { root, _ in
            let unsafe = root.appending(path: "selected\nfolder", directoryHint: .isDirectory)
            let literal = root.appending(path: "選択したフォルダ", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: unsafe, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: literal, withIntermediateDirectories: false)
            let hiddenName = try await SelectedFolderCatalog.read(from: unsafe).folderName
            let realName = try await SelectedFolderCatalog.read(from: literal).folderName
            #expect(hiddenName == nil)
            #expect(WorkspaceMenuLanguage.english.folderLabel(for: hiddenName) == "Selected folder")
            #expect(WorkspaceMenuLanguage.kana.folderLabel(for: hiddenName) == "えらんだふぉるだ")
            #expect(WorkspaceMenuLanguage.english.folderLabel(for: realName) == "選択したフォルダ")
        }
    }

    @Test func reservesOnlyOneRequestAndShowsNamesWithoutChangingTheDraft() async throws {
        let session = WorkspaceSession(source: "サンプル")
        let selected = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の原稿\r\n", to: selected)
        let originalDrafts = session.tabs.recoveryDrafts
        session.requestFolderCatalog()
        let id = try #require(session.folderCatalogRequest)
        #expect(session.isBusy)
        #expect(session.canEditSource == false)
        session.requestOpen()
        session.requestFolderCatalog()
        #expect(session.openRequest == nil)
        #expect(session.folderCatalogRequest == id)
        let catalog = try await fixtureCatalog()
        await session.readFolderCatalog(id) { catalog }
        let report = try #require(session.folderCatalogReport)
        #expect(report.id == id)
        #expect(report.catalog.names == catalog.names)
        #expect(session.folderCatalogRequest == nil)
        #expect(session.isBusy)
        session.dismissFolderCatalogReport(.init())
        #expect(session.folderCatalogReport?.id == id)
        session.dismissFolderCatalogReport(id)
        #expect(session.isBusy == false)
        #expect(session.tabs.selectedID == selected)
        #expect(session.tabs.recoveryDrafts == originalDrafts)
        #expect(session.canEditSource)
    }

    @Test(arguments: [false, true])
    func folderReadFailureKeepsTheLanguageOfItsOperation(_ opensEntry: Bool) async throws {
        let domain = "dev.hazakura.folder-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(.english)
        let session = WorkspaceSession(source: "原稿", appearanceStore: store)
        let draftID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の原稿\r\n", to: draftID)
        let drafts = session.tabs.recoveryDrafts
        session.requestFolderCatalog()
        let id = try #require(session.folderCatalogRequest)
        store.saveMenuLanguage(.kana)
        #expect(session.folderCatalogLanguage(for: id) == .english)
        #expect(session.folderCatalogLanguage(for: UUID()) == nil)

        if opensEntry {
            let catalog = try await fixtureCatalog()
            await session.readFolderCatalog(id) { catalog }
            #expect(session.folderCatalogReport?.language == .english)
            let entry = try #require(catalog.entries.first)
            try #require(session.prepareFolderEntry(reportID: id, entryID: entry.id))
            let openingID = try #require(session.folderEntryOpening?.id)
            session.startOpeningFolderEntry(openingID)
            await session.readPreparedFolderEntry(openingID) { _ in
                throw SelectedTextFile.ReadError.changedWhileReading
            }
            #expect(session.fileNotice == "Could not open the manuscript from the list. The file changed while it was being read. Select it again.")
        } else {
            await session.readFolderCatalog(id) { throw SelectedFolderCatalog.ScanError.tooManyEntries }
            #expect(session.fileNotice == "Could not list manuscripts in the folder. Choose a folder containing at most \(SelectedFolderCatalog.entryLimit) listable items and \(SelectedFolderCatalog.scanLimit) items in total.")
        }
        #expect(!session.isBusy)
        #expect(session.tabs.tabs.map(\.id) == [draftID])
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func sidebarEntryNotDownloadedGuidesFinderAndRefreshWithoutChangingTheDraft(_ language: WorkspaceMenuLanguage) async throws {
        let domain = "dev.hazakura.sidebar-not-downloaded-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = try #require(AppearancePreferenceStore(suiteName: domain))
        preferences.saveMenuLanguage(language)
        try await withFixture { folder, catalog in
            let file = folder.appending(path: "原稿.md")
            let original = try Data(contentsOf: file)
            let store = DraftRecoveryStore(directory: folder.appending(path: ".recovery"))
            let queue = RecoveryCheckpointQueue(store: store)
            let session = WorkspaceSession(source: "別の原稿", recovery: queue, appearanceStore: preferences)
            let window = makeWindow()
            defer { withExtendedLifetime(window) {} }
            session.window = window
            let draftID = try #require(session.tabs.selectedID)
            let edited = "手元の未保存原稿\r\n"
            session.applyCommittedSource(edited, to: draftID)
            let draft = try #require(session.tabs.recoveryDraft(for: draftID))
            await queue.waitForCurrentWorker()

            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let reportID = try #require(session.folderCatalogRequest)
            // Supply the list without retaining a root grant so the reserved read uses our closure.
            await session.readFolderCatalog(reportID) { catalog }
            let entry = try #require(catalog.entries.first { $0.name == file.lastPathComponent })
            try #require(session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id))
            let opening = try #require(session.folderEntryOpening)
            try #require(opening.forEditing && opening.hasStarted == false)
            session.startOpeningFolderEntry(opening.id)
            await session.readPreparedFolderEntry(opening.id) { reserved in
                #expect(reserved.entry.id == entry.id)
                throw SelectedTextFile.ReadError.notDownloaded
            }

            let expectedNotice = switch language {
            case .japanese:
                "一覧から原稿を開けませんでした。このファイルの本文はまだダウンロードされていません。" +
                    "Finderでこのファイルをダウンロードし、完了したら一覧を取り直して選んでください。"
            case .english:
                "Could not open the manuscript from the list. The file’s contents have not been downloaded. " +
                    "Download this file in Finder, then refresh the folder list and select it again."
            case .kana:
                "いちらんからげんこうをひらけませんでした。このふぁいるのほんぶんはまだだうんろーどされていません。" +
                    "Finderでこのふぁいるをだうんろーどし、おわったらいちらんをとりなおしてえらんでください。"
            }
            #expect(session.fileNotice == expectedNotice)
            #expect(session.sidebarFolderCatalog?.id == reportID)
            #expect(session.folderEntryOpening == nil && session.isBusy == false)
            #expect(session.tabs.tabs.map(\.id) == [draftID] && session.tabs.selectedID == draftID)
            let current = try #require(session.tabs.selectedTab)
            #expect(current.isDirty && current.originalSaveBaseline == nil)
            #expect(current.document.revision == draft.revision && Data(current.document.source.utf8) == Data(edited.utf8))
            #expect(session.tabs.recoveryDrafts == [draft])
            #expect(try await store.drafts() == [draft])
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func sidebarEntryUsesTheLanguageSavedWhenItsRowIsChosen() async throws {
        let domain = "dev.hazakura.sidebar-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(.japanese)
        let session = WorkspaceSession(source: "原稿", appearanceStore: store)
        session.workspaceDocumentsLayoutChanged(width: 900)
        let presentationID = try #require(session.workspaceDocumentsPresentationID)
        session.requestFolderCatalog(in: .sidebar)
        let reportID = try #require(session.folderCatalogRequest)
        let catalog = try await fixtureCatalog()
        await session.readFolderCatalog(reportID) { catalog }
        let entry = try #require(catalog.entries.first)

        store.saveMenuLanguage(.kana)
        try #require(session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id))
        let opening = try #require(session.folderEntryOpening)
        #expect(opening.language == .kana)
        store.saveMenuLanguage(.english)
        session.startOpeningFolderEntry(opening.id)
        await session.readPreparedFolderEntry(opening.id) { _ in throw SelectedFolderCatalog.ScanError.selectionChanged }
        #expect(session.fileNotice?.hasPrefix("いちらんからげんこうをひらけませんでした。") == true)
        #expect(session.sidebarFolderCatalog?.id == reportID)
        #expect(!session.isBusy)
    }

    @Test func sidebarCatalogRemainsUsableAfterOpeningAnEntryWithoutChangingTheDraft() async throws {
        try await withFixture { folder, catalog in
            let session = WorkspaceSession(source: "原稿")
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存の原稿", to: draftID)
            let drafts = session.tabs.recoveryDrafts
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let id = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(id) { catalog }
            #expect(session.sidebarFolderCatalog?.id == id)
            #expect(session.folderCatalogReport == nil)
            #expect(session.canEditSource && !session.isBusy)

            let entry = try #require(catalog.entries.first { $0.name == "原稿.md" })
            #expect(session.prepareSidebarFolderEntry(reportID: UUID(), presentationID: presentationID, entryID: entry.id) == false)
            try #require(session.prepareSidebarFolderEntry(reportID: id, presentationID: presentationID, entryID: entry.id))
            let openingID = try #require(session.folderEntryOpening?.id)
            #expect(session.folderEntryOpening?.hasStarted == false)
            session.startOpeningFolderEntry(openingID)
            await session.readPreparedFolderEntry(openingID) { opening in
                .init(file: try await opening.catalog.readEntry(opening.entry.id, from: folder))
            }
            #expect(session.tabs.selectedTab?.isReadOnly == true)
            #expect(session.tabs.selectedTab?.document.source == "# 原稿\r\n")
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(session.sidebarFolderCatalog?.id == id)
            #expect(!session.isBusy)
        }
    }

    @Test(arguments: [false, true])
    func hidingTheSidebarRetiresItsOpenWithoutLosingTheList(_ afterReadStarted: Bool) async throws {
        try await withFixture { folder, catalog in
            let session = WorkspaceSession(source: "原稿")
            let selectedID = try #require(session.tabs.selectedID)
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            let entry = try #require(catalog.entries.first)
            try #require(session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id))
            let openingID = try #require(session.folderEntryOpening?.id)
            if afterReadStarted {
                session.startOpeningFolderEntry(openingID)
                await session.readPreparedFolderEntry(openingID) { opening in
                    let file = try await opening.catalog.readEntry(opening.entry.id, from: folder)
                    let retiredID = session.workspaceDocumentsLayoutChanged(width: 639)
                    #expect(retiredID == openingID)
                    #expect(!session.canReadFolderEntry(openingID))
                    #expect(session.folderEntryOpening == nil)
                    #expect(session.isBusy)
                    session.requestOpen()
                    #expect(session.openRequest == nil)
                    session.workspaceDocumentsLayoutChanged(width: 900)
                    return .init(file: file)
                }
            } else {
                session.workspaceDocumentsLayoutChanged(width: 639)
                #expect(!session.isBusy)
                session.workspaceDocumentsLayoutChanged(width: 900)
                session.startOpeningFolderEntry(openingID)
                await session.readPreparedFolderEntry(openingID) { _ in
                    Issue.record("A retired entry must not open a picker.")
                    return nil
                }
            }
            #expect(!session.isBusy)
            #expect(session.folderEntryOpening == nil)
            #expect(session.sidebarFolderCatalog?.id == reportID)
            #expect(session.tabs.selectedID == selectedID)
            #expect(session.tabs.tabs.count == 1)
            #expect(session.fileNotice == nil)
            #expect(!session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id))
            let shownAgain = try #require(session.workspaceDocumentsPresentationID)
            try #require(shownAgain != presentationID)
            try #require(session.prepareSidebarFolderEntry(reportID: reportID, presentationID: shownAgain, entryID: entry.id))
            let newID = try #require(session.folderEntryOpening?.id)
            session.startOpeningFolderEntry(newID)
            await session.readPreparedFolderEntry(newID) { opening in
                .init(file: try await opening.catalog.readEntry(opening.entry.id, from: folder))
            }
            #expect(session.tabs.tabs.count == 2)
            #expect(session.tabs.selectedTab?.isReadOnly == true)
        }
    }

    @Test func hidingTheSidebarDoesNotRetireAnIndependentListOpen() async throws {
        try await withFixture { folder, catalog in
            let session = WorkspaceSession(source: "原稿")
            session.workspaceDocumentsLayoutChanged(width: 900)
            session.requestFolderCatalog()
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            let entry = try #require(catalog.entries.first)
            try #require(session.prepareFolderEntry(reportID: reportID, entryID: entry.id))
            let id = try #require(session.folderEntryOpening?.id)
            session.startOpeningFolderEntry(id)
            await session.readPreparedFolderEntry(id) { opening in
                let retiredID = session.workspaceDocumentsLayoutChanged(width: 639)
                #expect(retiredID == nil)
                #expect(session.canReadFolderEntry(id))
                return .init(file: try await opening.catalog.readEntry(opening.entry.id, from: folder))
            }
            #expect(session.tabs.tabs.count == 2)
            #expect(session.tabs.selectedTab?.isReadOnly == true)
        }
    }

    @Test(arguments: [false, true])
    func aHiddenSidebarCannotReuseAnOldMarkdownCreationAction(_ hideWhileSelecting: Bool) async throws {
        try await withFixture { root, _ in
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let session = WorkspaceSession(source: "原稿")
            session.workspaceDocumentsLayoutChanged(width: 900)
            let originalPresentation = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            let name = "作成候補.md"
            let destination = root.appending(path: name)

            if hideWhileSelecting {
                try #require(session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: originalPresentation, name: name))
                let requestID = try #require(session.folderCatalogRequest)
                await session.createSidebarMarkdown(requestID) { useSelection in
                    #expect(session.canReceiveSidebarMarkdownSelection(requestID))
                    session.workspaceDocumentsLayoutChanged(width: 639)
                    session.workspaceDocumentsLayoutChanged(width: 900)
                    #expect(!session.canReceiveSidebarMarkdownSelection(requestID))
                    await useSelection(root)
                }
            } else {
                session.workspaceDocumentsLayoutChanged(width: 639)
                #expect(!session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: originalPresentation, name: name))
                session.workspaceDocumentsLayoutChanged(width: 900)
            }

            #expect(!session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: originalPresentation, name: name))
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(session.folderCatalogRequest == nil)
            #expect(!session.isBusy)
            #expect(session.sidebarFolderCatalog?.id == reportID)
            let currentPresentation = try #require(session.workspaceDocumentsPresentationID)
            try #require(currentPresentation != originalPresentation)
            try #require(session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: currentPresentation, name: name))
            let requestID = try #require(session.folderCatalogRequest)
            await session.createSidebarMarkdown(requestID) { useSelection in await useSelection(root) }
            #expect(try Data(contentsOf: destination).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func sidebarCreationRejectsOldControlsEvenWhenLayoutNotificationsAreCoalesced(_ useZen: Bool) async throws {
        let session = WorkspaceSession(source: "原稿")
        session.workspaceDocumentsLayoutChanged(width: 900)
        let oldPresentation = try #require(session.workspaceDocumentsPresentationID)
        session.requestFolderCatalog(in: .sidebar)
        let reportID = try #require(session.folderCatalogRequest)
        let catalog = try await fixtureCatalog()
        await session.readFolderCatalog(reportID) { catalog }

        if useZen {
            session.toggleZenMode()
            #expect(session.isZenMode)
            session.toggleZenMode()
        } else {
            session.toggleSidePane(.documents)
            #expect(!session.showsSidePane(.documents))
            session.toggleSidePane(.documents)
        }
        #expect(!session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: oldPresentation, name: "新規.md"))
        let visiblePresentation = try #require(session.workspaceDocumentsPresentationID)
        try #require(session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: visiblePresentation, name: "新規.md"))
        let requestID = try #require(session.folderCatalogRequest)
        session.workspaceDocumentsLayoutChanged(width: 639)
        await session.createSidebarMarkdown(requestID) { _ in
            Issue.record("A retired creation request must not present the picker.")
        }
        #expect(!session.isBusy)
        #expect(session.sidebarFolderCatalog?.id == reportID)
    }

    @Test(arguments: [false, true])
    func sidebarMarkdownCreationSeparatesCreationFromTheListRefresh(_ exceedsLimit: Bool) async throws {
        let domain = "dev.hazakura.sidebar-creation-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(exceedsLimit ? .kana : .english)
        try await withFixture { root, initialCatalog in
            if exceedsLimit {
                let existingCount = try FileManager.default.contentsOfDirectory(atPath: root.path).count
                for index in existingCount..<SelectedFolderCatalog.scanLimit {
                    try Data().write(to: root.appending(path: ".excluded-\(index)"))
                }
            }
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let session = WorkspaceSession(source: "初稿", appearanceStore: store)
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            let draft = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存", to: draft)
            let drafts = session.tabs.recoveryDrafts
            session.requestFolderCatalog(in: .sidebar)
            let initialID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(initialID) { catalog }

            store.saveMenuLanguage(exceedsLimit ? .english : .kana)
            try #require(session.requestSidebarMarkdownCreation(reportID: initialID, presentationID: presentationID, name: "新規.md"))
            let id = try #require(session.folderCatalogRequest)
            store.saveMenuLanguage(.japanese)
            let banner = ScratchWorkspaceView(session: session).banner
            if exceedsLimit {
                #expect(banner == "Choose the folder again to confirm where to create the manuscript.")
            } else {
                #expect(banner == "ふぉるだをえらびなおして、つくるばしょをかくにんしてください。")
            }
            await session.createSidebarMarkdown(id) { useSelection in await useSelection(root) }

            #expect(try Data(contentsOf: root.appending(path: "新規.md")).isEmpty)
            #expect(session.tabs.selectedID == draft && session.tabs.recoveryDrafts == drafts)
            #expect(session.folderCatalogRequest == nil && !session.isBusy)
            if exceedsLimit {
                #expect(session.sidebarFolderCatalog?.id == initialID)
                #expect(session.fileNotice == "Created “新規.md”, but could not refresh the list.")
            } else {
                #expect(session.sidebarFolderCatalog?.id != initialID)
                #expect(session.sidebarFolderCatalog?.catalog.names.contains("新規.md") == true)
                #expect(session.fileNotice == "「新規.md」をつくりました。")
            }
            let visibleNames = try #require(session.sidebarFolderCatalog?.catalog.names)
            #expect(Set(initialCatalog.names).isSubset(of: Set(visibleNames)))
        }
    }

    @Test func sidebarMarkdownCreationReportsAnExistingNameWithoutReplacingIt() async throws {
        let domain = "dev.hazakura.sidebar-creation-conflict-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(.english)
        try await withFixture { root, _ in
            let existing = root.appending(path: "原稿.md")
            let original = try Data(contentsOf: existing)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let session = WorkspaceSession(source: "未保存", appearanceStore: store)
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            try #require(session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: "原稿.md"))
            let id = try #require(session.folderCatalogRequest)
            store.saveMenuLanguage(.kana)
            await session.createSidebarMarkdown(id) { useSelection in await useSelection(root) }
            #expect(session.fileNotice == "Could not create the manuscript. An item with that name already exists.")
            #expect(try Data(contentsOf: existing) == original)
            #expect(session.sidebarFolderCatalog?.id == reportID)
            #expect(!session.isBusy)
        }
    }

    @Test(arguments: [false, true])
    func sidebarMarkdownCreationDoesNotWriteAfterCancellationOrComposition(_ composing: Bool) async throws {
        try await withFixture { root, _ in
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let session = WorkspaceSession(source: "原稿")
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            let draft = try #require(session.tabs.selectedID)
            session.requestFolderCatalog(in: .sidebar)
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            #expect(session.requestSidebarMarkdownCreation(reportID: UUID(), presentationID: presentationID, name: "新規.md") == false)
            #expect(session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: "../範囲外.md") == false)
            try #require(session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: "新規.md"))
            let id = try #require(session.folderCatalogRequest)
            await session.createSidebarMarkdown(id) { useSelection in
                if composing { session.tabs.setComposing(true, in: draft) } else { session.cancelFolderCatalog(id) }
                await useSelection(root)
            }
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "新規.md").path) == false)
            #expect(session.sidebarFolderCatalog?.id == reportID)
            #expect(session.fileNotice == nil && !session.isBusy)
        }
    }

    @Test func sidebarMarkdownCreationRejectsRepeatedPickerCallbacksAndDoesNotUnlockEarly() async throws {
        try await withFixture { root, _ in
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let session = WorkspaceSession(source: "原稿")
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            try #require(session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: "新規.md"))
            let id = try #require(session.folderCatalogRequest)
            await session.createSidebarMarkdown(id) { useSelection in
                await useSelection(root)
                session.cancelFolderCatalog(id)
                #expect(session.isBusy && session.folderCatalogRequest == id)
                await useSelection(root)
            }
            #expect(session.fileNotice == "「新規.md」を作成しました。")
            #expect(try Data(contentsOf: root.appending(path: "新規.md")).isEmpty)
            #expect(!session.isBusy)
        }
    }

    enum ChildCreationOutcome: CaseIterable {
        case refreshed, exceedsLimit, wrongFolder, wrongAncestor, cancelled, composing
    }

    @Test(arguments: ChildCreationOutcome.allCases)
    func sidebarChildCreationKeepsTheTrailAndSeparatesPublicationFromRefresh(_ outcome: ChildCreationOutcome) async throws {
        try await withFixture { root, _ in
            let parent = root.appending(path: "部", directoryHint: .isDirectory)
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            let name = "新規.md"
            let newFile = child.appending(path: name)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            if outcome == .exceedsLimit {
                for index in 0..<SelectedFolderCatalog.scanLimit {
                    try Data().write(to: child.appending(path: ".excluded-\(index)"))
                }
            }
            let rootCatalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let parentRow = try #require(rootCatalog.subfolders.first)
            let session = WorkspaceSession(source: "原稿")
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            let draft = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存", to: draft)
            let drafts = session.tabs.recoveryDrafts
            session.requestFolderCatalog(in: .sidebar)
            let rootID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(rootID) { rootCatalog }
            try #require(session.requestSidebarSubfolder(reportID: rootID, childID: parentRow.id))
            let parentID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(parentID) { try await rootCatalog.readSubfolder(parentRow.id, from: root) }
            let catalog = try #require(session.sidebarFolderCatalog?.catalog)
            let row = try #require(catalog.subfolders.first)
            try #require(session.requestSidebarSubfolder(reportID: parentID, childID: row.id))
            let childID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(childID) { try await catalog.readSubfolder(row.id, from: parent) }

            #expect(session.requestSidebarMarkdownCreation(reportID: parentID, presentationID: presentationID, name: name) == false)
            try #require(session.requestSidebarMarkdownCreation(reportID: childID, presentationID: presentationID, name: name))
            let id = try #require(session.folderCatalogRequest)
            await session.createSidebarMarkdown(id) { useSelection in
                if outcome == .cancelled { session.cancelFolderCatalog(id) }
                if outcome == .composing { session.tabs.setComposing(true, in: draft) }
                let selection = switch outcome {
                case .wrongFolder: child
                case .wrongAncestor: root
                default: parent
                }
                await useSelection(selection)
            }
            if outcome == .composing { session.tabs.setComposing(false, in: draft) }

            #expect(session.canReturnToSidebarParent && !session.isBusy)
            #expect(session.tabs.selectedID == draft && session.tabs.recoveryDrafts == drafts)
            #expect(FileManager.default.fileExists(atPath: parent.appending(path: name).path) == false)
            #expect(FileManager.default.fileExists(atPath: root.appending(path: name).path) == false)
            if outcome == .refreshed || outcome == .exceedsLimit {
                #expect(try Data(contentsOf: newFile).isEmpty)
            } else {
                #expect(FileManager.default.fileExists(atPath: newFile.path) == false)
            }
            if outcome == .refreshed {
                #expect(session.sidebarFolderCatalog?.id == id)
                #expect(session.sidebarFolderCatalog?.catalog.names == [name])
                #expect(session.fileNotice == "「\(name)」を作成しました。")
                #expect(session.requestSidebarRefresh(reportID: childID) == false)
                session.returnToSidebarParent(from: id)
                let updatedParent = try #require(session.sidebarFolderCatalog)
                #expect(updatedParent.id != parentID)
                try #require(session.requestSidebarSubfolder(reportID: updatedParent.id, childID: row.id))
                let reopened = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(reopened) { try await updatedParent.catalog.readSubfolder(row.id, from: parent) }
                #expect(session.sidebarFolderCatalog?.id == reopened)
                #expect(session.sidebarFolderCatalog?.catalog.names == [name])
            } else {
                #expect(session.sidebarFolderCatalog?.id == childID)
                switch outcome {
                case .exceedsLimit: #expect(session.fileNotice?.contains("作成しましたが、一覧を更新できませんでした") == true)
                case .wrongFolder, .wrongAncestor: #expect(session.fileNotice?.contains("原稿を作成できませんでした") == true)
                default: #expect(session.fileNotice == nil)
                }
                session.returnToSidebarParent(from: childID)
                #expect(session.sidebarFolderCatalog?.id == parentID)
            }
            let current = try #require(session.sidebarFolderCatalog?.id)
            session.returnToSidebarParent(from: current)
            if outcome == .refreshed {
                let updatedParentID = try #require(session.sidebarFolderCatalog?.id)
                session.returnToSidebarParent(from: updatedParentID)
            }
            #expect(session.sidebarFolderCatalog?.id == rootID)
            #expect(!session.canReturnToSidebarParent)
        }
    }

    @Test func sidebarRootRefreshReplacesOnlyTheCurrentReportAfterSuccess() async throws {
        try await withFixture { root, _ in
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let session = WorkspaceSession(source: "初稿")
            let draft = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存の原稿", to: draft)
            let drafts = session.tabs.recoveryDrafts
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let initial = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(initial) { catalog }
            let entry = try #require(catalog.entries.first)

            try #require(session.requestSidebarRefresh(reportID: initial))
            let cancelled = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(cancelled) { nil }
            #expect(session.sidebarFolderCatalog?.id == initial)

            try Data([0]).write(to: root.appending(path: "追加.md"))
            try #require(session.requestSidebarRefresh(reportID: initial))
            let replacement = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(replacement) { try await catalog.refresh(from: root) }
            #expect(session.sidebarFolderCatalog?.id == replacement)
            #expect(session.sidebarFolderCatalog?.catalog.names.contains("追加.md") == true)
            #expect(!session.prepareSidebarFolderEntry(reportID: initial, presentationID: presentationID, entryID: entry.id))
            #expect(!session.canReturnToSidebarParent && !session.isBusy)
            #expect(session.tabs.selectedID == draft && session.tabs.recoveryDrafts == drafts)
        }
    }

    @Test func sidebarChildRefreshKeepsTheTrailAndInvalidatesTheOldActions() async throws {
        try await withFixture { parent, _ in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let catalog = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(catalog.subfolders.first)
            let session = WorkspaceSession(source: "原稿")
            let draft = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存", to: draft)
            let drafts = session.tabs.recoveryDrafts
            session.requestFolderCatalog(in: .sidebar)
            let parentID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(parentID) { catalog }
            try #require(session.requestSidebarSubfolder(reportID: parentID, childID: row.id))
            let childID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(childID) { try await catalog.readSubfolder(row.id, from: parent) }
            let old = try #require(session.sidebarFolderCatalog)
            try Data().write(to: child.appending(path: "追加.md"))

            #expect(!session.requestSidebarRefresh(reportID: parentID))
            try #require(session.requestSidebarRefresh(reportID: childID))
            let cancelledID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(cancelledID) {
                session.cancelFolderCatalog(cancelledID)
                return try await catalog.refreshSubfolder(old.catalog, from: parent)
            }
            #expect(session.sidebarFolderCatalog?.id == childID)

            try #require(session.requestSidebarRefresh(reportID: childID))
            let updatedID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(updatedID) { try await catalog.refreshSubfolder(old.catalog, from: parent) }
            #expect(session.sidebarFolderCatalog?.id == updatedID)
            #expect(session.sidebarFolderCatalog?.catalog.names == ["追加.md"])
            #expect(!session.requestSidebarRefresh(reportID: childID))
            session.returnToSidebarParent(from: updatedID)
            let updatedParent = try #require(session.sidebarFolderCatalog)
            #expect(updatedParent.id != parentID)
            try #require(session.requestSidebarSubfolder(reportID: updatedParent.id, childID: row.id))
            let reopenID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reopenID) { try await updatedParent.catalog.readSubfolder(row.id, from: parent) }
            #expect(session.sidebarFolderCatalog?.catalog.names == ["追加.md"])
            #expect(session.tabs.selectedID == draft && session.tabs.recoveryDrafts == drafts)
        }
    }

    @Test func sidebarExpandsOneChildAndCanReturnWithoutChangingTheDraft() async throws {
        try await withFixture { parent, _ in
            let child = parent.appending(path: "章.rtfd", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            try Data("子の原稿".utf8).write(to: child.appending(path: "本文.md"))
            let catalog = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(catalog.subfolders.first)
            let session = WorkspaceSession(source: "原稿")
            let draft = try #require(session.tabs.selectedID)
            session.applyCommittedSource("未保存", to: draft)
            let drafts = session.tabs.recoveryDrafts
            session.workspaceDocumentsLayoutChanged(width: 900)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            session.requestFolderCatalog(in: .sidebar)
            let parentID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(parentID) { catalog }

            #expect(session.requestSidebarSubfolder(reportID: UUID(), childID: row.id) == false)
            session.tabs.setComposing(true, in: draft)
            #expect(session.requestSidebarSubfolder(reportID: parentID, childID: row.id) == false)
            session.tabs.setComposing(false, in: draft)
            try #require(session.requestSidebarSubfolder(reportID: parentID, childID: row.id))
            let cancelledID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(cancelledID) {
                session.cancelFolderCatalog(cancelledID)
                return try await catalog.readSubfolder(row.id, from: parent)
            }
            #expect(session.sidebarFolderCatalog?.id == parentID)
            #expect(!session.canReturnToSidebarParent)

            try #require(session.requestSidebarSubfolder(reportID: parentID, childID: row.id))
            let wrongSelection = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(wrongSelection) { try await catalog.readSubfolder(row.id, from: child) }
            #expect(session.sidebarFolderCatalog?.id == parentID)
            #expect(session.fileNotice != nil)

            try #require(session.requestSidebarSubfolder(reportID: parentID, childID: row.id))
            let childID = try #require(session.folderCatalogRequest)
            guard case let .sidebarChild(report, listed)? = session.folderCatalogPresentation(for: childID) else {
                Issue.record("The request must carry the listed child and its parent snapshot.")
                return
            }
            await session.readFolderCatalog(childID) { try await report.catalog.readSubfolder(listed.id, from: parent) }
            #expect(session.sidebarFolderCatalog?.id == childID)
            #expect(session.sidebarFolderCatalog?.catalog.names == ["本文.md"])
            #expect(session.folderCatalogReport == nil && session.canEditSource && !session.isBusy)
            #expect(session.tabs.selectedID == draft && session.tabs.recoveryDrafts == drafts)
            #expect(session.requestSidebarSubfolder(reportID: parentID, childID: row.id) == false)

            let expanded = try #require(session.sidebarFolderCatalog)
            let file = try #require(expanded.catalog.entries.first)
            try #require(session.prepareSidebarFolderEntry(reportID: expanded.id, presentationID: presentationID, entryID: file.id))
            let opening = try #require(session.folderEntryOpening)
            #expect(opening.isFromSidebar)
            session.startOpeningFolderEntry(opening.id)
            await session.readPreparedFolderEntry(opening.id) { opening in
                .init(file: try await opening.catalog.readEntry(opening.entry.id, from: child))
            }
            #expect(session.tabs.selectedTab?.isReadOnly == true)
            #expect(session.tabs.selectedTab?.document.source == "子の原稿")
            #expect(session.tabs.recoveryDrafts == drafts)

            session.returnToSidebarParent(from: parentID)
            #expect(session.sidebarFolderCatalog?.id == childID)
            session.returnToSidebarParent(from: childID)
            #expect(session.sidebarFolderCatalog?.id == parentID)
            #expect(!session.canReturnToSidebarParent)
        }
    }

    @Test func sidebarBoundsFolderHistoryAndANewRootDropsIt() async throws {
        try await withFixture { root, _ in
            let limit = WorkspaceSession.sidebarFolderDepthLimit
            var directory = root
            for _ in 0...limit {
                directory = directory.appending(path: "章", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let session = WorkspaceSession(source: "原稿")
            session.requestFolderCatalog(in: .sidebar)
            let rootID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(rootID) { try await SelectedFolderCatalog.read(from: root, includingSubfolders: true) }
            var parent = root
            for _ in 0..<limit {
                let report = try #require(session.sidebarFolderCatalog)
                let child = try #require(report.catalog.subfolders.first)
                try #require(session.requestSidebarSubfolder(reportID: report.id, childID: child.id))
                let id = try #require(session.folderCatalogRequest)
                await session.readFolderCatalog(id) { try await report.catalog.readSubfolder(child.id, from: parent) }
                try #require(session.sidebarFolderCatalog?.id == id)
                parent = parent.appending(path: child.name, directoryHint: .isDirectory)
            }
            let deepest = try #require(session.sidebarFolderCatalog)
            let next = try #require(deepest.catalog.subfolders.first)
            #expect(session.sidebarFolderDepthLimitReached)
            #expect(session.requestSidebarSubfolder(reportID: deepest.id, childID: next.id) == false)
            #expect(session.folderCatalogRequest == nil)

            session.requestFolderCatalog(in: .sidebar)
            let replacement = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(replacement) { try await SelectedFolderCatalog.read(from: root, includingSubfolders: true) }
            #expect(session.sidebarFolderCatalog?.id == replacement)
            #expect(session.canReturnToSidebarParent == false)
            #expect(session.sidebarFolderDepthLimitReached == false)
        }
    }

    @Test func sidebarDoesNotConsumeRowsDuringCompositionOrAnotherRequest() async throws {
        let session = WorkspaceSession(source: "原稿")
        let catalog = try await fixtureCatalog()
        session.workspaceDocumentsLayoutChanged(width: 900)
        let presentationID = try #require(session.workspaceDocumentsPresentationID)
        session.requestFolderCatalog(in: .sidebar)
        let id = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(id) { catalog }
        let entry = try #require(catalog.entries.first)
        let document = try #require(session.tabs.selectedID)
        let (window, view) = try attachNativeEditor(to: session)
        defer { window.close() }
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        #expect(session.prepareSidebarFolderEntry(reportID: id, presentationID: presentationID, entryID: entry.id) == false)
        session.dismissSidebarFolderCatalog(id)
        #expect(session.sidebarFolderCatalog?.id == id && view.hasMarkedText())
        view.unmarkText()
        session.tabs.setComposing(true, in: document)
        #expect(session.prepareSidebarFolderEntry(reportID: id, presentationID: presentationID, entryID: entry.id) == false)
        session.tabs.setComposing(false, in: document)
        session.requestFolderCatalog()
        let sheetID = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(sheetID) { catalog }
        #expect(session.prepareSidebarFolderEntry(reportID: id, presentationID: presentationID, entryID: entry.id) == false)
        #expect(session.sidebarFolderCatalog?.id == id && session.folderCatalogReport?.id == sheetID)
        session.dismissFolderCatalogReport(sheetID)
        session.requestFolderCatalog(in: .sidebar)
        let refreshID = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(refreshID) {
            session.cancelFolderCatalog(refreshID)
            return catalog
        }
        #expect(session.sidebarFolderCatalog?.id == id)

        session.requestFolderCatalog(in: .sidebar)
        let replacementID = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(replacementID) { catalog }
        session.dismissSidebarFolderCatalog(id)
        #expect(session.prepareSidebarFolderEntry(reportID: id, presentationID: presentationID, entryID: entry.id) == false)
        #expect(session.sidebarFolderCatalog?.id == replacementID)
        session.dismissSidebarFolderCatalog(replacementID)
        #expect(session.sidebarFolderCatalog == nil)
        #expect(session.prepareSidebarFolderEntry(reportID: replacementID, presentationID: presentationID, entryID: entry.id) == false)
    }

    @Test func initialAndLateCompositionDoNotPresentTheCatalog() async throws {
        let session = WorkspaceSession(source: "サンプル")
        let selected = try #require(session.tabs.selectedID)
        session.tabs.setComposing(true, in: selected)
        session.requestFolderCatalog()
        #expect(session.folderCatalogRequest == nil)
        session.tabs.setComposing(false, in: selected)
        session.requestFolderCatalog()
        let id = try #require(session.folderCatalogRequest)
        let catalog = try await fixtureCatalog()
        await session.readFolderCatalog(id) {
            session.tabs.setComposing(true, in: selected)
            return catalog
        }
        #expect(session.folderCatalogReport == nil)
        #expect(session.folderCatalogRequest == nil)
    }

    @Test func nativeCompositionBlocksTheFolderCatalogCommandBeforeModelNotification() throws {
        let session = WorkspaceSession(source: "原稿")
        let (window, view) = try attachNativeEditor(to: session)
        defer { window.close() }
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        #expect(!session.canRequestFolderCatalog)
        session.requestFolderCatalog()
        #expect(session.folderCatalogRequest == nil)
        #expect(view.hasMarkedText())
    }

    @Test(arguments: [true, false])
    func nativeCompositionAroundCatalogReadDoesNotPublish(beforePicker: Bool) async throws {
        let catalog = try await fixtureCatalog()
        let session = WorkspaceSession(source: "原稿")
        let (window, view) = try attachNativeEditor(to: session)
        defer { window.close() }
        session.requestFolderCatalog()
        let id = try #require(session.folderCatalogRequest)
        if beforePicker { markText(in: view) }
        await session.readFolderCatalog(id) {
            #expect(!beforePicker, "The picker must not run during composition.")
            if !beforePicker { markText(in: view) }
            return catalog
        }
        #expect(view.hasMarkedText() && !session.tabs.isComposing)
        #expect(window.firstResponder === view)
        #expect(session.folderCatalogReport == nil)
        #expect(!session.isBusy)
    }

    @Test(arguments: [true, false])
    func nativeCompositionAroundEntryReadKeepsTheDraftAndSelection(beforePicker: Bool) async throws {
        try await withFixture { folder, catalog in
            let session = WorkspaceSession(source: "原稿")
            let (window, view) = try attachNativeEditor(to: session)
            defer { window.close() }
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("確定済みの原稿", to: draftID)
            let drafts = session.tabs.recoveryDrafts
            session.requestFolderCatalog()
            let reportID = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(reportID) { catalog }
            let entry = try #require(catalog.entries.first { $0.name == "原稿.md" })
            try #require(session.prepareFolderEntry(reportID: reportID, entryID: entry.id))
            let id = try #require(session.folderEntryOpening?.id)
            session.startOpeningFolderEntry(id)
            if beforePicker { markText(in: view) }
            await session.readPreparedFolderEntry(id) { opening in
                #expect(!beforePicker, "The re-selection picker must not run during composition.")
                let file = try await opening.catalog.readEntry(opening.entry.id, from: folder)
                if !beforePicker { markText(in: view) }
                return .init(file: file)
            }
            #expect(view.hasMarkedText() && !session.tabs.isComposing)
            #expect(window.firstResponder === view)
            #expect(session.tabs.tabs.map(\.id) == [draftID])
            #expect(session.tabs.selectedID == draftID)
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(!session.isBusy)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func readFailureIsReportedOnlyWhileTheFolderRequestStillApplies(
        openingEntry: Bool, beginsComposition: Bool
    ) async throws {
        let catalog = try await fixtureCatalog()
        let session = WorkspaceSession(source: "原稿")
        let (window, view) = try attachNativeEditor(to: session)
        defer { window.close() }
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定済みの原稿", to: documentID)
        let drafts = session.tabs.recoveryDrafts
        session.requestFolderCatalog()
        let catalogID = try #require(session.folderCatalogRequest)

        if openingEntry {
            await session.readFolderCatalog(catalogID) { catalog }
            let entry = try #require(catalog.entries.first)
            try #require(session.prepareFolderEntry(reportID: catalogID, entryID: entry.id))
            let entryID = try #require(session.folderEntryOpening?.id)
            session.startOpeningFolderEntry(entryID)
            await session.readPreparedFolderEntry(entryID) { _ in
                if beginsComposition { markText(in: view) }
                throw SelectedFolderCatalog.ScanError.selectionChanged
            }
        } else {
            await session.readFolderCatalog(catalogID) {
                if beginsComposition { markText(in: view) }
                throw SelectedFolderCatalog.ScanError.accessDenied
            }
        }

        #expect(view.hasMarkedText() == beginsComposition)
        #expect(!session.tabs.isComposing && window.firstResponder === view)
        if beginsComposition {
            #expect(session.fileNotice == nil)
        } else {
            let prefix = openingEntry ? "一覧から原稿を開けませんでした。" : "フォルダの一覧を取得できませんでした。"
            #expect(session.fileNotice?.hasPrefix(prefix) == true)
        }
        #expect(session.folderCatalogReport == nil)
        #expect(!session.isBusy)
        #expect(session.tabs.tabs.map(\.id) == [documentID])
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test func nativeCompositionDoesNotConsumeTheListOrStartTheStagedSelection() async throws {
        let catalog = try await fixtureCatalog()
        let session = WorkspaceSession(source: "原稿")
        let (window, view) = try attachNativeEditor(to: session)
        defer { window.close() }
        session.requestFolderCatalog()
        let report = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(report) { catalog }
        let entry = try #require(catalog.entries.first)
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        #expect(!session.prepareFolderEntry(reportID: report, entryID: entry.id))
        #expect(session.folderCatalogReport?.id == report)
        #expect(session.folderEntryOpening == nil)

        view.unmarkText()
        try #require(session.prepareFolderEntry(reportID: report, entryID: entry.id))
        let id = try #require(session.folderEntryOpening?.id)
        markText(in: view)
        session.startOpeningFolderEntry(id)
        #expect(session.folderEntryOpening?.hasStarted == false)
        #expect(view.hasMarkedText())
        view.unmarkText()
        session.startOpeningFolderEntry(id)
        #expect(session.folderEntryOpening?.hasStarted == true)
    }

    private func attachNativeEditor(to session: WorkspaceSession) throws -> (NSWindow, NSTextView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        session.window = window
        return (window, view)
    }

    private func markText(in view: NSTextView) {
        view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func cancellingThePickerOrReadDoesNotPublishAndCannotStartAnotherReadInFlight() async throws {
        let session = WorkspaceSession(source: "サンプル")
        session.requestFolderCatalog()
        let dismissed = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(dismissed) { nil }
        #expect(session.folderCatalogReport == nil)
        #expect(session.fileNotice == nil)
        session.requestFolderCatalog()
        let id = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(dismissed) {
            Issue.record("A stale task must not open another picker.")
            return nil
        }
        let catalog = try await fixtureCatalog()
        await session.readFolderCatalog(id) {
            session.cancelFolderCatalog(id)
            #expect(session.isBusy)
            session.requestFolderCatalog()
            #expect(session.folderCatalogRequest == nil)
            return catalog
        }
        #expect(session.folderCatalogReport == nil)
        #expect(session.isBusy == false)
    }

    @Test func explicitOpenReadsOnlyOneListedEntryAndRetainsTheDraft() async throws {
        try await withFixture { folder, catalog in
            let session = WorkspaceSession(source: "初期原稿")
            let draftID = try #require(session.tabs.selectedID)
            session.applyCommittedSource("変更した原稿", to: draftID)
            let drafts = session.tabs.recoveryDrafts
            session.requestFolderCatalog()
            let id = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(id) { catalog }
            let entry = try #require(catalog.entries.first { $0.name == "原稿.md" })
            #expect(session.prepareFolderEntry(reportID: UUID(), entryID: entry.id) == false)
            #expect(session.prepareFolderEntry(reportID: id, entryID: Data("他の原稿.md".utf8)) == false)
            let prepared = session.prepareFolderEntry(reportID: id, entryID: entry.id)
            #expect(prepared)
            let request = try #require(session.folderEntryOpening)
            #expect(session.folderCatalogReport == nil)
            #expect(session.isBusy)
            await session.readPreparedFolderEntry(request.id) { _ in
                Issue.record("Staging an entry must not start the OS picker or read.")
                return nil
            }
            session.startOpeningFolderEntry(request.id)
            await session.readPreparedFolderEntry(request.id) { opening in
                #expect(opening.entry.id == entry.id)
                await session.readPreparedFolderEntry(opening.id) { _ in
                    Issue.record("A running request must not be read twice.")
                    return nil
                }
                return .init(file: try await opening.catalog.readEntry(opening.entry.id, from: folder))
            }
            #expect(session.folderEntryOpening == nil)
            #expect(session.isBusy == false)
            #expect(session.tabs.tabs.count == 2)
            #expect(session.tabs.selectedTab?.isReadOnly == true)
            #expect(session.tabs.selectedTab?.document.source == "# 原稿\r\n")
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(session.tabs.tabs.first?.id == draftID)
        }
    }

    @Test(arguments: [false, true])
    func cancelOrLateCompositionDiscardsTheOpenedSnapshot(_ cancel: Bool) async throws {
        try await withFixture { folder, catalog in
            let session = WorkspaceSession(source: "左の原稿")
            let draftID = try #require(session.tabs.selectedID)
            session.requestFolderCatalog()
            let id = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(id) { catalog }
            let entry = try #require(catalog.entries.first)
            let prepared = session.prepareFolderEntry(reportID: id, entryID: entry.id)
            try #require(prepared)
            let request = try #require(session.folderEntryOpening)
            session.startOpeningFolderEntry(request.id)
            await session.readPreparedFolderEntry(request.id) { opening in
                let file = try await opening.catalog.readEntry(opening.entry.id, from: folder)
                if cancel {
                    session.cancelFolderEntry(opening.id)
                    #expect(session.isBusy)
                    session.requestOpen()
                    #expect(session.openRequest == nil)
                } else {
                    session.tabs.setComposing(true, in: draftID)
                }
                return .init(file: file)
            }
            #expect(session.folderEntryOpening == nil)
            #expect(session.isBusy == false)
            #expect(session.tabs.selectedID == draftID)
            #expect(session.tabs.tabs.count == 1)
        }
    }

    @Test func aLateFailureAfterClearingTheWindowDoesNotReplaceTheNoticeOrOpenATab() async throws {
        let catalog = try await fixtureCatalog()
        let session = WorkspaceSession(source: "原稿")
        session.requestFolderCatalog()
        let listID = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(listID) { catalog }
        let entry = try #require(catalog.entries.first)
        let prepared = session.prepareFolderEntry(reportID: listID, entryID: entry.id)
        try #require(prepared)
        let id = try #require(session.folderEntryOpening?.id)
        session.startOpeningFolderEntry(id)
        await session.readPreparedFolderEntry(id) { _ in
            session.clearFolderCatalog()
            throw SelectedFolderCatalog.ScanError.selectionChanged
        }
        #expect(session.tabs.tabs.count == 1)
        #expect(session.fileNotice == nil)
        #expect(session.folderEntryOpening == nil)
        #expect(session.isBusy == false)
    }

    @Test func fullTabsOrExpiredReportsDoNotPrepareAnOpen() async throws {
        let catalog = try await fixtureCatalog()
        let session = WorkspaceSession(source: "初期原稿")
        for _ in 1..<ScratchTabs.limit { session.newTab() }
        #expect(session.tabs.canCreateTab == false)
        session.requestFolderCatalog()
        let id = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(id) { catalog }
        let entry = try #require(catalog.entries.first)
        #expect(session.prepareFolderEntry(reportID: id, entryID: entry.id) == false)
        session.dismissFolderCatalogReport(id)
        #expect(session.prepareFolderEntry(reportID: id, entryID: entry.id) == false)
        #expect(session.folderEntryOpening == nil)
    }

    @Test func scanFailureUsesFixedMessagesWithoutRetainingTheRequest() async throws {
        let session = WorkspaceSession(source: "サンプル")
        session.requestFolderCatalog()
        let id = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(id) { throw SelectedFolderCatalog.ScanError.tooManyEntries }
        #expect(session.folderCatalogReport == nil)
        #expect(session.folderCatalogRequest == nil)
        #expect(session.fileNotice?.contains("512") == true)
        #expect(session.fileNotice?.contains("2048") == true)
        #expect(session.isBusy == false)
    }

    private func fixtureCatalog() async throws -> SelectedFolderCatalog {
        try await withFixture { _, catalog in catalog }
    }

    private func withFixture<Result>(
        _ body: (URL, SelectedFolderCatalog) async throws -> Result
    ) async throws -> Result {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-workspace-catalog-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("# 原稿\r\n".utf8).write(to: folder.appending(path: "原稿.md"))
        try Data([0, 0, 0]).write(to: folder.appending(path: "補足.txt"))
        return try await body(folder, SelectedFolderCatalog.read(from: folder))
    }
}
