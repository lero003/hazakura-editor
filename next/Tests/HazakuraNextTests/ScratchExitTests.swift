import AppKit
import Darwin
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct ScratchExitTests {
    @Test func closeTabMenuKeepsNativeCompositionAndOtherDrafts() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = WindowPresentationProbe()
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        let session = try #require(delegate.session)
        let file = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        let tabItem = try #require(file.item(withTitle: "選択中のタブを閉じる"))
        let tabAction = try #require(tabItem.action)

        let other = try #require(session.tabs.selectedID)
        session.tabs.applyCommittedSource("別タブの未保存原稿", to: other)
        let drafts = session.tabs.recoveryDrafts
        session.newTab()
        let selected = try #require(session.tabs.selectedID)
        try #require(selected != other)
        window.reportsActive = true
        let editor = try installTextView(in: window)
        editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        #expect(!delegate.validateMenuItem(tabItem))
        _ = delegate.perform(tabAction, with: tabItem)
        #expect(session.tabs.selectedID == selected && editor.hasMarkedText())

        editor.unmarkText()
        try #require(delegate.validateMenuItem(tabItem))
        _ = delegate.perform(tabAction, with: tabItem)
        #expect(session.tabs.tabs.map(\.id) == [other])
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.pendingDiscard == nil && probe.prompts.isEmpty)
        #expect(window.hideCount == 0 && delegate.window === window)
    }

    @Test func cleanWindowCloseAndReopenPreserveTheWorkspaceButDoNotChangeQuit() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = WindowPresentationProbe()
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        let session = try #require(delegate.session)
        session.newTab()
        let ids = session.tabs.tabs.map(\.id)
        let active = try #require(session.tabs.selectedID)
        let editor = try installTextView(in: window)
        editor.string = "合成原稿"
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)

        window.performClose(nil)
        #expect(window.hideCount == 1)
        #expect(delegate.window === window && delegate.session === session)
        #expect(probe.prompts.isEmpty)
        _ = delegate.applicationShouldHandleReopen(.shared, hasVisibleWindows: true)
        #expect(window.showCount == 0)
        _ = delegate.applicationShouldHandleReopen(.shared, hasVisibleWindows: false)
        #expect(window.showCount == 1)
        #expect(delegate.session === session)
        #expect(session.tabs.tabs.map(\.id) == ids && session.tabs.selectedID == active)
        #expect(window.firstResponder === editor && editor.selectedRange() == selection)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateNow)
        #expect(probe.prompts.isEmpty)
    }

    enum SaveOutcome: Sendable { case saved, laterEdit, cancelled }

    @Test(arguments: [false, true], [SaveOutcome.saved, .laterEdit, .cancelled])
    func saveAndExitRequiresTheConfirmedDraftAndRepliesAtMostOnce(quits: Bool, outcome: SaveOutcome) async throws {
        func requestExit(_ delegate: ScratchApplicationDelegate, window: NSWindow) {
            if quits {
                #expect(delegate.applicationShouldTerminate(.shared) == .terminateLater)
            } else {
                #expect(!delegate.windowShouldClose(window))
            }
        }
        let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonical)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-window-save-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if directory.resolvingSymlinksInPath().path == directory.path {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
        let probe = ExitProbe()
        let delegate = probe.makeDelegate(recovery: RecoveryCheckpointQueue(store: store))
        let window = WindowPresentationProbe()
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        let session = try #require(delegate.session)
        let dirty = try #require(session.tabs.selectedID)
        session.applyCommittedSource("明示保存する原稿", to: dirty)
        session.newTab()
        let clean = try #require(session.tabs.selectedID)
        requestExit(delegate, window: window)
        let initial = try #require(probe.prompts.last?.save)
        session.applyCommittedSource("確認後に変わった原稿", to: dirty)
        initial()
        #expect(session.firstSaveRequest == nil && window.hideCount == 0 && session.tabs.selectedID == clean)
        #expect(probe.replies == (quits ? [false] : []))
        session.applyCommittedSource("明示保存する原稿", to: dirty)
        requestExit(delegate, window: window)
        let prompt = try #require(probe.prompts.last)
        let save = try #require(prompt.save)
        initial() // This old confirmation cannot start a save during the new one.
        #expect(session.firstSaveRequest == nil)
        save()
        let request = try #require(session.firstSaveRequest)
        #expect(session.tabs.selectedID == dirty)
        #expect(window.hideCount == 0)
        save() // Replaying consent cannot start another save.
        prompt.finish(true) // Old discard reply cannot overtake a save in progress.
        #expect(session.firstSaveRequest?.id == request.id)
        if quits {
            #expect(delegate.applicationShouldTerminate(.shared) == .terminateLater)
            #expect(probe.prompts.count == 2 && probe.replies == [false])
        }
        if outcome == .laterEdit { session.applyCommittedSource("別タブの後続入力", to: clean) }
        let file = directory.appending(path: "draft.md")
        if outcome == .cancelled {
            session.cancelFirstSave(request.id)
            session.cancelFirstSave(request.id)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        } else {
            await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(url: file, needsStop: false))
            #expect(try Data(contentsOf: file) == Data("明示保存する原稿".utf8))
        }
        #expect(window.hideCount == (!quits && outcome == .saved ? 1 : 0))
        #expect(delegate.session === session && session.tabs.tabs.map(\.id) == [dirty, clean])
        let remaining: [String] = switch outcome {
        case .saved: []
        case .laterEdit: ["別タブの後続入力"]
        case .cancelled: ["明示保存する原稿"]
        }
        #expect(session.tabs.recoveryDrafts.map(\.source) == remaining)
        #expect(probe.replies == (quits ? [false, outcome == .saved] : []))
    }

    @Test(arguments: [false, true], [SaveOutcome.saved, .laterEdit, .cancelled])
    func savesConfirmedDraftsInOrderAndKeepsPartialProgress(quits: Bool, outcome: SaveOutcome) async throws {
        let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonical)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-batch-save-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if directory.resolvingSymlinksInPath().path == directory.path {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let probe = ExitProbe()
        let delegate = probe.makeDelegate(recovery: queue)
        let window = WindowPresentationProbe()
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        let session = try #require(delegate.session)
        let first = try #require(session.tabs.selectedID)
        session.applyCommittedSource("最初の原稿\r\n", to: first)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.applyCommittedSource("次の原稿\n", to: second)
        session.newTab()
        let previouslySelected = try #require(session.tabs.selectedID)

        if quits {
            #expect(delegate.applicationShouldTerminate(.shared) == .terminateLater)
        } else {
            #expect(!delegate.windowShouldClose(window))
        }
        let prompt = try #require(probe.prompts.last)
        #expect(prompt.ticket.count == 2)
        let save = try #require(prompt.save)
        save()
        let firstRequest = try #require(session.firstSaveRequest)
        #expect(firstRequest.attempt.documentID == first)
        if outcome == .laterEdit { session.applyCommittedSource("確認後に修正\n", to: second) }
        let firstURL = directory.appending(path: "first.md")
        await session.writeRequestedFirstSave(firstRequest.id, to: SelectedOpenAccess(url: firstURL, needsStop: false))
        #expect(try Data(contentsOf: firstURL) == Data("最初の原稿\r\n".utf8))
        #expect(session.tabs.recoveryDraft(for: first) == nil)
        let secondURL = directory.appending(path: "second.md")
        if outcome == .laterEdit {
            #expect(session.firstSaveRequest == nil)
        } else {
            let secondRequest = try #require(session.firstSaveRequest)
            #expect(secondRequest.attempt.documentID == second && probe.replies.isEmpty)
            session.cancelFirstSave(firstRequest.id) // The old task's deferred cancellation cannot cancel the next panel.
            if outcome == .cancelled {
                session.cancelFirstSave(secondRequest.id)
            } else {
                await session.writeRequestedFirstSave(secondRequest.id, to: SelectedOpenAccess(url: secondURL, needsStop: false))
                #expect(try Data(contentsOf: secondURL) == Data("次の原稿\n".utf8))
            }
        }
        save()
        prompt.finish(true)
        #expect(probe.replies == (quits ? [outcome == .saved] : []))
        #expect(!session.isBusy && delegate.session === session)
        #expect(window.hideCount == (!quits && outcome == .saved ? 1 : 0))
        #expect(session.tabs.tabs.map(\.id) == [first, second, previouslySelected])
        if outcome == .saved {
            #expect(session.tabs.selectedID == previouslySelected)
            if !quits {
                _ = delegate.applicationShouldHandleReopen(.shared, hasVisibleWindows: false)
                #expect(window.showCount == 1 && delegate.session === session)
                #expect(session.tabs.selectedID == previouslySelected)
            }
        } else if outcome == .cancelled {
            #expect(session.tabs.selectedID == second)
        }
        #expect(FileManager.default.fileExists(atPath: secondURL.path) == (outcome == .saved))
        await queue.waitForCurrentWorker()
        #expect(try await store.drafts() == session.tabs.recoveryDrafts)
        #expect(session.tabs.recoveryDraft(for: second)?.source == (outcome == .saved ? nil : outcome == .cancelled ? "次の原稿\n" : "確認後に修正\n"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func saveAllBeforeExitStopsAtOriginalByteConflict(quits: Bool) async throws {
        let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonical)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-exit-conflict-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if directory.resolvingSymlinksInPath().path == directory.path {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let originalURL = directory.appending(path: "original.md")
        let bom = Data([0xEF, 0xBB, 0xBF])
        let originalBytes = bom + Data("原本\r\n".utf8)
        try originalBytes.write(to: originalURL, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let probe = ExitProbe()
        let delegate = probe.makeDelegate(recovery: queue)
        let window = WindowPresentationProbe()
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        let session = try #require(delegate.session)
        let first = try #require(session.tabs.selectedID)
        let firstSource = "先に保存する原稿\r\n"
        session.applyCommittedSource(firstSource, to: first)

        session.requestOpenForEditing()
        let open = try #require(session.openRequest)
        await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(url: originalURL, needsStop: false) }
        let original = try #require(session.tabs.selectedID)
        let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
        try #require(baseline.originalBytes == originalBytes)
        let draftSource = "手元の下書き\r\n"
        session.applyCommittedSource(draftSource, to: original)
        let draft = try #require(session.tabs.recoveryDraft(for: original))
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.applyCommittedSource("後続の原稿\n", to: last)
        let laterDraft = try #require(session.tabs.recoveryDraft(for: last))
        try #require(session.tabs.tabs.map(\.id) == [first, original, last])

        if quits {
            try #require(delegate.applicationShouldTerminate(.shared) == .terminateLater)
        } else {
            window.performClose(nil)
        }
        let prompt = try #require(probe.prompts.first)
        #expect(prompt.ticket.destination == (quits ? .application : .window))
        try #require(prompt.ticket.count == 3)
        let save = try #require(prompt.save)
        save()
        let request = try #require(session.firstSaveRequest)
        try #require(request.attempt.documentID == first)
        #expect(probe.replies.isEmpty && window.hideCount == 0)

        // Simulate an external edit while the first draft's destination is still pending.
        let externalBytes = bom + Data("外部\r\n".utf8)
        try externalBytes.write(to: originalURL)
        let firstURL = directory.appending(path: "first.md")
        await session.writeRequestedFirstSave(request.id, to: SelectedOpenAccess(url: firstURL, needsStop: false))
        // The first save starts the original writer in its follow-up, but does not await it.
        await session.waitForCurrentOriginalSave()

        let firstBytes = Data(firstSource.utf8)
        #expect(try Data(contentsOf: firstURL) == firstBytes)
        #expect(session.tabs.tabs.first?.originalSaveBaseline?.originalBytes == firstBytes)
        #expect(session.tabs.tabs.first?.isDirty == false)
        #expect(try Data(contentsOf: originalURL) == externalBytes)
        #expect(session.tabs.tabs.map(\.id) == [first, original, last])
        #expect(session.tabs.selectedID == original)
        #expect(session.tabs.selectedTab?.document.source == draftSource)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.selectedOriginalSaveConflict != nil)
        #expect(session.exitNotice?.hasPrefix("途中まで保存しました。") == true)
        #expect(session.firstSaveRequest == nil && session.isBusy == false)
        #expect(probe.prompts.count == 1 && probe.replies == (quits ? [false] : []))
        #expect(window.hideCount == 0 && delegate.window === window && delegate.session === session)

        #expect(session.tabs.recoveryDrafts == [draft, laterDraft])
        await queue.waitForCurrentWorker()
        let persisted = try await store.drafts()
        #expect(persisted.count == 2 && persisted.contains(draft) && persisted.contains(laterDraft))
    }

    @Test func windowCloseKeepsEditedSessionUntilExplicitDiscard() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.tabs.applyCommittedSource("編集済み", to: id)

        window.performClose(nil)
        #expect(probe.prompts.map(\.ticket.destination) == [.window])
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        let first = try #require(probe.prompts.first)
        first.finish(false)
        #expect(delegate.session === session)
        #expect(session.tabs.selectedTab?.document.source == "編集済み")

        #expect(delegate.windowShouldClose(window) == false)
        let second = try #require(probe.prompts.last)
        first.finish(true) // Stale callback must not consent to the second attempt.
        #expect(delegate.session === session)
        second.finish(true)
        #expect(delegate.session == nil)
        #expect(probe.replies.isEmpty)
    }

    @Test func quitReplyRejectsChangedDraftAndIgnoresDuplicateCompletion() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.tabs.applyCommittedSource("編集済み", to: id)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        #expect(delegate.windowShouldClose(window) == false)
        #expect(probe.prompts.map(\.ticket.destination) == [.application])
        let stale = try #require(probe.prompts.first)
        session.tabs.applyCommittedSource("新しい変更", to: id)
        stale.finish(true)
        stale.finish(false)
        #expect(probe.replies == [false])
        #expect(session.tabs.selectedTab?.document.source == "新しい変更")

        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        let fresh = try #require(probe.prompts.last)
        fresh.finish(true)
        fresh.finish(true)
        #expect(probe.replies == [false, true])
    }

    @Test func windowMenuActionsDoNotOperateOnAnOffscreenSession() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        #expect(window.isVisible == false)
        for selector in ["newTab:", "openFile:", "exportHTML:", "exportPDF:", "exportEPUB:",
                         "toggleLMode:", "toggleZenMode:", "jumpToSourceLine:", "searchSource:"] {
            let action = NSSelectorFromString(selector)
            try #require(delegate.responds(to: action))
            let item = NSMenuItem(title: "Command", action: action, keyEquivalent: "")
            #expect(delegate.validateMenuItem(item) == false)
            _ = delegate.perform(action, with: nil)
        }
        #expect(session.tabs.tabs.count == 1)
        #expect(session.openRequest == nil)
        #expect(session.exportRequest == nil)
        #expect(session.lineJumpRequest == nil)
        #expect(session.sourceSearchRequest == nil)
        #expect(session.isLMode == false)

        session.toggleLMode()
        let toggle = NSSelectorFromString("toggleLMode:")
        let item = NSMenuItem(title: "えるモード", action: toggle, keyEquivalent: "")
        #expect(delegate.validateMenuItem(item) == false)
        #expect(item.state == .on)
        _ = delegate.perform(toggle, with: nil)
        #expect(session.isLMode)
        #expect(session.isZenMode == false)

        let pane = WorkspaceSession.SidePane.preview
        let paneToggle = NSSelectorFromString("toggleSidePane:")
        try #require(delegate.responds(to: paneToggle))
        let paneItem = NSMenuItem(title: pane.title, action: paneToggle, keyEquivalent: "")
        paneItem.tag = pane.rawValue
        #expect(delegate.validateMenuItem(paneItem) == false)
        #expect(paneItem.state == .on)
        _ = delegate.perform(paneToggle, with: paneItem)
        #expect(session.showsSidePane(pane))
        session.toggleSidePane(pane)
        #expect(delegate.validateMenuItem(paneItem) == false)
        #expect(paneItem.state == .off)

        session.toggleZenMode()
        let zenToggle = NSSelectorFromString("toggleZenMode:")
        let zenItem = NSMenuItem(title: "集中表示", action: zenToggle, keyEquivalent: "")
        #expect(delegate.validateMenuItem(zenItem) == false)
        #expect(zenItem.state == .on)
        _ = delegate.perform(zenToggle, with: nil)
        #expect(session.isZenMode)
    }

    @Test func appearanceMenuReflectsOverrideButCannotChangeAnOffscreenWindow() throws {
        let delegate = ScratchApplicationDelegate(source: "# 原稿")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        session.setAppearance(.dark)
        try #require(session.appearance == .dark)

        let action = NSSelectorFromString("chooseAppearance:")
        try #require(delegate.responds(to: action))
        for choice in WorkspaceSession.Appearance.allCases {
            let item = NSMenuItem(title: "Appearance", action: action, keyEquivalent: "")
            item.tag = choice.rawValue
            #expect(delegate.validateMenuItem(item) == false)
            #expect(item.state == (choice == .dark ? .on : .off))
            _ = delegate.perform(action, with: item)
            #expect(session.appearance == .dark)
        }
    }

    @Test func cleanQuitInvalidatesPendingSystemDocumentOpen() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).md")
        delegate.application(.shared, open: [file])
        let window = delegate.prepareWindow(makeWindow: { WindowPresentationProbe() })
        defer { window.close() }
        delegate.finishStartupDocumentDelivery()
        let session = try #require(delegate.session)
        try #require(session.systemDocumentRequestID != nil)

        #expect(delegate.applicationShouldTerminate(.shared) == .terminateNow)
        #expect(session.systemDocumentRequestID == nil)
    }

    @Test(arguments: [false, true])
    func quitDuringSystemDocumentReadPreservesManuscripts(hasUnsavedDraft: Bool) async throws {
        let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonical)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-quit-system-open-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if directory.resolvingSymlinksInPath().path == directory.path {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let diskSource = "OSが選択した原稿\r\n"
        let file = directory.appending(path: "original.md")
        let diskBytes = Data(diskSource.utf8)
        try diskBytes.write(to: file)
        let store = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
        let recovery = RecoveryCheckpointQueue(store: store)
        let probe = ExitProbe()
        let delegate = probe.makeDelegate(recovery: recovery)
        delegate.application(.shared, open: [file])
        let window = delegate.prepareWindow(makeWindow: { WindowPresentationProbe() })
        defer { window.close() }
        let session = try #require(delegate.session)
        let initial = try #require(session.tabs.selectedID)
        let draftSource = "別タブの未保存原稿\r\n"
        if hasUnsavedDraft {
            session.applyCommittedSource(draftSource, to: initial)
            session.newTab()
        }
        await recovery.waitForCurrentWorker()
        let selected = try #require(session.tabs.selectedID)
        let tabIDs = session.tabs.tabs.map(\.id)
        let drafts = session.tabs.recoveryDrafts
        #expect(drafts.map(\.source) == (hasUnsavedDraft ? [draftSource] : []))

        delegate.finishStartupDocumentDelivery()
        let id = try #require(session.systemDocumentRequestID)
        if hasUnsavedDraft {
            #expect(delegate.applicationShouldTerminate(.shared) == .terminateCancel)
            #expect(session.systemDocumentRequestID == id)
        }
        var delivered = false
        await session.readSystemDocuments(id) { url in
            // Quit while the session is still awaiting the reader's result.
            #expect(session.isBusy)
            #expect(delegate.applicationShouldTerminate(.shared) == (hasUnsavedDraft ? .terminateCancel : .terminateNow))
            #expect(session.systemDocumentRequestID == (hasUnsavedDraft ? id : nil))
            let result = try await SelectedTextFile.read(from: url)
            delivered = true
            return result
        }

        #expect(delivered)
        #expect(session.systemDocumentRequestID == nil && session.isBusy == false)
        #expect(delegate.session === session && probe.prompts.isEmpty && probe.replies.isEmpty)
        if hasUnsavedDraft {
            #expect(session.tabs.tabs.dropLast().map(\.id) == tabIDs)
            #expect(session.tabs.selectedTab?.document.source == diskSource)
            #expect(session.tabs.tabs.first?.document.source == draftSource)
        } else {
            #expect(session.tabs.tabs.map(\.id) == tabIDs && session.tabs.selectedID == selected)
            #expect(session.tabs.selectedTab?.document.source == "# 原稿")
        }
        await recovery.waitForCurrentWorker()
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(try await store.drafts() == drafts)
        #expect(try Data(contentsOf: file) == diskBytes)
    }

    @Test func pendingPDFExportBlocksNativeWindowAndQuitWithoutDiscarding() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = WindowPresentationProbe()
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        let session = try #require(delegate.session)
        session.requestExport(.pdf)
        let request = try #require(session.exportRequest)

        #expect(delegate.windowShouldClose(window) == false)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        #expect(probe.prompts.isEmpty)
        #expect(probe.replies.isEmpty)

        #expect(window.hideCount == 0)
        session.cancelExport(request.id)
        window.performClose(nil)
        #expect(window.hideCount == 1)
        #expect(delegate.session === session)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
    }

    @Test func unconfirmedAssistBlocksWindowCloseAndQuitEvenWithACleanModel() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let editor = try installTextView(in: window)
        try #require(session.beginAssistCommit(documentID: id, editor: editor, sourceBeforeEdit: "# 原稿"))
        editor.string = "編集面にだけある本文"
        session.finishAssistCommit(confirmed: false)

        #expect(!delegate.windowShouldClose(window))
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateCancel)
        #expect(probe.prompts.isEmpty)
        #expect(probe.replies.isEmpty)
        #expect(session.exitNotice == session.assistCloseNotice)
        #expect(session.tabs.selectedTab?.document.revision == 0)
        #expect(editor.string == "編集面にだけある本文")

        editor.string = "# 原稿"
        session.applyCommittedSource(editor.string, to: id)
        #expect(session.exitNotice == nil)
        window.performClose(nil)
        #expect(delegate.session === session)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateNow)
    }

    @Test(arguments: [false, true])
    func unconfirmedAssistInvalidatesEarlierExitConsent(isQuit: Bool) throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let editor = try installTextView(in: window)
        session.applyCommittedSource("確定済み", to: id)
        if isQuit {
            try #require(delegate.applicationShouldTerminate(.shared) == .terminateLater)
        } else {
            #expect(!delegate.windowShouldClose(window))
        }
        let prompt = try #require(probe.prompts.first)
        try #require(session.beginAssistCommit(documentID: id, editor: editor, sourceBeforeEdit: "確定済み"))
        session.finishAssistCommit(confirmed: false)
        prompt.finish(true)

        #expect(delegate.session === session)
        #expect(probe.replies == (isQuit ? [false] : []))
        #expect(session.tabs.selectedTab?.document.source == "確定済み")
        #expect(session.hasUnconfirmedAssistEdit)
    }

    @Test func nativeMarkedTextBlocksCleanWindowCloseAndQuitBeforeModelNotification() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let view = try installTextView(in: window)
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)

        #expect(!delegate.windowShouldClose(window))
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateCancel)
        #expect(probe.prompts.isEmpty)
        #expect(view.hasMarkedText())
        #expect(session.tabs.selectedTab?.document.source == "# 原稿")
        view.unmarkText()
        window.performClose(nil)
        #expect(delegate.session === session)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateNow)
    }

    @Test(arguments: [false, true])
    func markedTextInvalidatesApprovedExitBeforeModelNotification(isQuit: Bool) throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let view = try installTextView(in: window)
        session.applyCommittedSource("確定済み", to: id)
        if isQuit {
            try #require(delegate.applicationShouldTerminate(.shared) == .terminateLater)
        } else {
            #expect(!delegate.windowShouldClose(window))
        }
        let prompt = try #require(probe.prompts.first)
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        prompt.finish(true)
        #expect(delegate.session === session)
        #expect(probe.replies == (isQuit ? [false] : []))
        #expect(view.hasMarkedText())
        #expect(session.tabs.selectedTab?.document.source == "確定済み")
        view.unmarkText()
        #expect(!delegate.windowShouldClose(window))
        #expect(probe.prompts.count == 2)
        probe.prompts.last?.finish(false)
    }

    private func installTextView(in window: NSWindow) throws -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        return view
    }

    private func markText(in view: NSTextView) {
        view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func composingOrOpeningBlocksCloseAndQuitWithoutPresentingDiscard() throws {
        let probe = ExitProbe()
        let delegate = probe.makeDelegate()
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        session.tabs.setComposing(true, in: id)
        #expect(delegate.windowShouldClose(window) == false)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        session.tabs.setComposing(false, in: id)
        session.requestOpen()
        #expect(delegate.windowShouldClose(window) == false)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        #expect(probe.prompts.isEmpty)
        #expect(probe.replies.isEmpty)
    }
}

// Observe AppKit presentation calls without making a test window visible.
@MainActor
private final class WindowPresentationProbe: NSWindow {
    private(set) var hideCount = 0
    private(set) var showCount = 0
    var reportsActive = false
    override var isKeyWindow: Bool { reportsActive || super.isKeyWindow }
    override var isVisible: Bool { reportsActive || super.isVisible }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 900, height: 660),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
    }

    override func orderOut(_ sender: Any?) { hideCount += 1 }
    override func makeKeyAndOrderFront(_ sender: Any?) { showCount += 1 }
}

@MainActor
private final class ExitProbe {
    typealias Prompt = (ticket: WindowExitGate.Ticket, save: (@MainActor () -> Void)?, finish: @MainActor (Bool) -> Void)
    var prompts: [Prompt] = []
    var replies: [Bool] = []

    func makeDelegate(recovery: RecoveryCheckpointQueue? = nil) -> ScratchApplicationDelegate {
        ScratchApplicationDelegate(source: "# 原稿", recovery: recovery, presentExit: { [weak self] _, ticket, save, finish in
            self?.prompts.append((ticket, save, finish))
        }, replyToQuit: { [weak self] _, allow in
            self?.replies.append(allow)
        })
    }
}
