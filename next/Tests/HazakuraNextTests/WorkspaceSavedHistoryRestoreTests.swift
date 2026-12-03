import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceSavedHistoryRestoreTests {
    @Test func exactReviewedVersionIsOneRecoverableEditBeforeExplicitSave() async throws {
        try await withFixture { files in
            let editor = try await files.openEditor(workingSource: Fixture.workingSource)
            defer { editor.detach() }
            let session = editor.session
            let prior = try await files.history.record(Fixture.priorSource, for: editor.key, at: .distantPast)
            let manifest = files.historyDirectory.appending(path: "versions.manifest")
            let originalHistory = try Data(contentsOf: manifest)
            try await files.expectDraft(for: editor, source: Fixture.workingSource)

            let panel = try editor.openHistory()
            let listed = try await session.loadSavedHistory(panel, earlierFiles: false)
            try #require(listed == [prior])
            let comparison = try await session.compareSavedHistory(prior.id, earlierFiles: false, for: panel)
            let expectedDiff = try await LineDiff.compare(before: Fixture.priorSource, after: Fixture.workingSource)
            try #require(comparison == expectedDiff)
            guard case .rows = expectedDiff else { Issue.record("Expected a changed comparison."); return }
            #expect(session.readySavedHistoryRestoreID == nil, "Comparing must not schedule an edit.")
            editor.expectSource(Fixture.workingSource, revision: editor.initialRevision)
            #expect(editor.undo.canUndo == false)

            editor.window.simulatedSheet = NSWindow()
            editor.window.reportsKey = false
            let ready = try editor.confirmRestore(prior.id, panel: panel)
            editor.window.reportsKey = true
            session.performSavedHistoryRestore(ready, documentID: editor.id, in: editor.view)
            #expect(session.readySavedHistoryRestoreID == ready, "The sheet is still attached.")
            editor.window.simulatedSheet = nil
            editor.window.reportsKey = false
            session.performSavedHistoryRestore(ready, documentID: editor.id, in: editor.view)
            #expect(session.readySavedHistoryRestoreID == ready, "The editor window is not key yet.")
            editor.window.reportsKey = true
            editor.window.reportsVisible = false
            session.performSavedHistoryRestore(ready, documentID: editor.id, in: editor.view)
            #expect(session.readySavedHistoryRestoreID == ready, "The editor window is not visible yet.")
            editor.expectSource(Fixture.workingSource, revision: editor.initialRevision)
            #expect(editor.undo.canUndo == false)
            try await files.expectDraft(for: editor, source: Fixture.workingSource)

            editor.window.reportsVisible = true
            session.performSavedHistoryRestore(ready, documentID: editor.id, in: editor.view)
            session.performSavedHistoryRestore(ready, documentID: editor.id, in: editor.view)
            #expect(session.readySavedHistoryRestoreID == nil)
            editor.expectSource(Fixture.priorSource, revision: editor.initialRevision + 1)
            #expect(session.tabs.selectedTab?.isDirty == true)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == editor.originalVersion)
            try await files.expectDraft(for: editor, source: Fixture.priorSource)
            #expect(try Data(contentsOf: files.file) == Fixture.originalBytes)

            try #require(editor.undo.canUndo)
            editor.undo.undo()
            editor.expectSource(Fixture.workingSource, revision: editor.initialRevision + 2)
            #expect(editor.undo.canUndo == false, "One Undo returns to the pre-restore draft.")
            try await files.expectDraft(for: editor, source: Fixture.workingSource)
            #expect(try Data(contentsOf: files.file) == Fixture.originalBytes)

            try #require(editor.undo.canRedo)
            editor.undo.redo()
            editor.expectSource(Fixture.priorSource, revision: editor.initialRevision + 3)
            #expect(editor.undo.canRedo == false)
            try await files.expectDraft(for: editor, source: Fixture.priorSource)
            #expect(try Data(contentsOf: files.file) == Fixture.originalBytes)
            #expect(try Data(contentsOf: manifest) == originalHistory, "Restore, Undo and Redo never write history.")

            let requestedSave = session.requestOriginalSave()
            let save = try #require(requestedSave)
            await save.value
            #expect(try Data(contentsOf: files.file) == Fixture.bom + Data(Fixture.priorSource.utf8))
            #expect(session.tabs.selectedTab?.isDirty == false)
            let checkpoints = try await files.recovery.drafts()
            #expect(checkpoints.isEmpty)
        }
    }

    enum Review: CaseIterable, Sendable { case notCompared, identical, earlierFile }

    @Test(arguments: Review.allCases)
    func restoreRequiresAChangedComparisonFromTheExactFile(_ review: Review) async throws {
        try await withFixture { files in
            let earlier: SavedVersionHistory.Entry?
            if review == .earlierFile {
                earlier = try await files.replaceFileAfterRecordingHistory()
            } else {
                earlier = nil
            }
            let editor = try await files.openEditor()
            defer { editor.detach() }
            let session = editor.session
            let entry: SavedVersionHistory.Entry
            switch review {
            case .notCompared: entry = try await files.history.record(Fixture.priorSource, for: editor.key, at: .distantPast)
            case .identical: entry = try await files.history.record(Fixture.originalSource, for: editor.key, at: .distantPast)
            case .earlierFile: entry = try #require(earlier)
            }
            let panel = try editor.openHistory()
            let exact = try await session.loadSavedHistory(panel, earlierFiles: false)
            try #require(exact == (review == .earlierFile ? [] : [entry]))
            switch review {
            case .notCompared: break
            case .identical:
                let diff = try await session.compareSavedHistory(entry.id, earlierFiles: false, for: panel)
                try #require(diff == .identical)
            case .earlierFile:
                let fallback = try await session.loadSavedHistory(panel, earlierFiles: true)
                try #require(fallback == [entry])
                let diff = try await session.compareSavedHistory(entry.id, earlierFiles: true, for: panel)
                let expected = try await LineDiff.compare(before: Fixture.priorSource, after: Fixture.originalSource)
                try #require(diff == expected)
                guard case .rows = expected else { Issue.record("Expected a changed comparison."); return }
            }

            #expect(session.canRestoreSavedHistory(entry.id, for: panel) == false)
            let prepared = session.prepareSavedHistoryRestore(entry.id, for: panel)
            #expect(prepared == false)
            #expect(session.savedHistoryPanel?.id == panel)
            #expect(session.readySavedHistoryRestoreID == nil)
            editor.expectSource(Fixture.originalSource, revision: editor.initialRevision)
            #expect(editor.undo.canUndo == false)
            #expect(session.tabs.selectedTab?.isDirty == false)
            let checkpoints = try await files.recovery.drafts()
            #expect(checkpoints.isEmpty)
            #expect(try Data(contentsOf: files.file) == Fixture.originalBytes)
            if review == .earlierFile {
                #expect(try Data(contentsOf: files.earlierFile) == Data(Fixture.priorSource.utf8))
            }
        }
    }

    enum TargetChange: CaseIterable, Sendable { case revision, window }

    @Test(arguments: TargetChange.allCases)
    func approvedRestoreIsDiscardedIfItsRevisionOrWindowChanges(_ change: TargetChange) async throws {
        try await withFixture { files in
            let editor = try await files.openEditor()
            defer { editor.detach() }
            let session = editor.session
            let prior = try await files.history.record(Fixture.priorSource, for: editor.key, at: .distantPast)
            let panel = try editor.openHistory()
            let diff = try await session.compareSavedHistory(prior.id, earlierFiles: false, for: panel)
            let expected = try await LineDiff.compare(before: Fixture.priorSource, after: Fixture.originalSource)
            try #require(diff == expected)
            guard case .rows = expected else { Issue.record("Expected a changed comparison."); return }
            let ready = try editor.confirmRestore(prior.id, panel: panel)

            let newWindow = SyntheticWindow()
            let latest = "原稿の別の確定版\r\n"
            switch change {
            case .revision: session.applyCommittedSource(latest, to: editor.id)
            case .window: session.window = newWindow
            }
            session.performSavedHistoryRestore(ready, documentID: editor.id, in: editor.view)
            #expect(session.readySavedHistoryRestoreID == nil)
            #expect(Data(editor.view.string.utf8) == Data(Fixture.originalSource.utf8))
            #expect(editor.undo.canUndo == false)
            switch change {
            case .revision:
                #expect(session.tabs.selectedTab?.document.revision == editor.initialRevision + 1)
                #expect(session.tabs.selectedTab?.document.source == latest)
                try await files.expectDraft(for: editor, source: latest)
            case .window:
                #expect(session.window === newWindow)
                editor.expectSource(Fixture.originalSource, revision: editor.initialRevision)
                let checkpoints = try await files.recovery.drafts()
                #expect(checkpoints.isEmpty)
            }
            #expect(try Data(contentsOf: files.file) == Fixture.originalBytes)
        }
    }

    private final class SyntheticWindow: NSWindow {
        var reportsKey = true
        var reportsVisible = true
        var simulatedSheet: NSWindow?
        override var isKeyWindow: Bool { reportsKey }
        override var isVisible: Bool { reportsVisible }
        override var attachedSheet: NSWindow? { simulatedSheet }
    }

    @MainActor
    private struct Editor {
        let session: WorkspaceSession
        let window: SyntheticWindow
        let view: NSTextView
        let id: UUID
        let initialRevision: UInt64
        let key: SavedVersionHistory.DocumentKey
        let originalVersion: SelectedTextFile.Version
        let undo: UndoManager
        private let coordinator: TextKitEditor.Coordinator

        init(session: WorkspaceSession, window: SyntheticWindow, tab: ScratchTabs.Tab, file: URL) throws {
            self.session = session
            self.window = window
            let id = tab.id
            self.id = id
            initialRevision = tab.document.revision
            let baseline = try #require(tab.originalSaveBaseline)
            originalVersion = baseline.version
            key = try SavedVersionHistory.DocumentKey(exactFileURL: file, version: baseline.version)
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
            let focused = window.makeFirstResponder(view)
            try #require(focused && window.firstResponder === view)
            try #require(undo.canUndo == false)
        }

        func detach() {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }

        func openHistory(sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
            session.requestSavedHistory()
            return try #require(session.savedHistoryPanel?.id, sourceLocation: sourceLocation)
        }

        func confirmRestore(_ entry: UUID, panel: UUID, sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
            try #require(session.canRestoreSavedHistory(entry, for: panel), sourceLocation: sourceLocation)
            let prepared = session.prepareSavedHistoryRestore(entry, for: panel)
            try #require(prepared, sourceLocation: sourceLocation)
            #expect(session.savedHistoryPanel == nil, sourceLocation: sourceLocation)
            return try #require(session.readySavedHistoryRestoreID, sourceLocation: sourceLocation)
        }

        func expectSource(_ source: String, revision: UInt64, sourceLocation: SourceLocation = #_sourceLocation) {
            let bytes = Data(source.utf8)
            #expect(Data(view.string.utf8) == bytes, sourceLocation: sourceLocation)
            #expect(session.tabs.selectedID == id, sourceLocation: sourceLocation)
            #expect(session.tabs.selectedTab?.document.revision == revision, sourceLocation: sourceLocation)
            #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == bytes, sourceLocation: sourceLocation)
        }
    }

    @MainActor
    private struct Fixture {
        static let originalSource = "# 合成原稿🌸\r\n最新 o\u{0308}\n"
        static let priorSource = "# 合成原稿🌸\r\n以前 e\u{0301}\r\n"
        static let workingSource = "# 合成原稿🌸\r\n未保存の改稿 あ\u{3099}\r末尾"
        static let bom = Data([0xEF, 0xBB, 0xBF])
        static let originalBytes = bom + Data(originalSource.utf8)

        let file: URL
        let earlierFile: URL
        let historyDirectory: URL
        let history: SavedVersionHistoryStore
        let recovery: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue

        init(directory: URL) {
            file = directory.appending(path: "synthetic.md")
            earlierFile = directory.appending(path: "earlier.md")
            historyDirectory = directory.appending(path: "history", directoryHint: .isDirectory)
            history = SavedVersionHistoryStore(directory: historyDirectory)
            recovery = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            queue = RecoveryCheckpointQueue(store: recovery)
        }

        func replaceFileAfterRecordingHistory() async throws -> SavedVersionHistory.Entry {
            try Data(Self.priorSource.utf8).write(to: file, options: .withoutOverwriting)
            let version = try await SelectedTextFile.read(from: file).version
            let key = try SavedVersionHistory.DocumentKey(exactFileURL: file, version: version)
            let entry = try await history.record(Self.priorSource, for: key, at: .distantPast)
            // Keep the old file alive so the new file at its path cannot reuse its identity.
            try #require(WorkspaceSavedHistoryRestoreTests.canonicalPath(file) == file.path)
            try #require(earlierFile.deletingLastPathComponent().path == file.deletingLastPathComponent().path)
            try #require(!FileManager.default.fileExists(atPath: earlierFile.path))
            try FileManager.default.moveItem(at: file, to: earlierFile)
            return entry
        }

        func openEditor(workingSource: String? = nil) async throws -> Editor {
            try Self.originalBytes.write(to: file, options: .withoutOverwriting)
            _ = NSApplication.shared
            let window = SyntheticWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                         styleMask: [.titled], backing: .buffered, defer: true)
            let session = WorkspaceSession(source: "別の合成原稿", recovery: queue, savedVersionHistoryStore: history)
            session.window = window
            session.requestOpenForEditing()
            let request = try #require(session.openRequest)
            await session.openSelectedFileForEditing(request, choose: { _ in
                SelectedOpenAccess(url: file, needsStop: false)
            })
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.isReadOnly == false && tab.originalSaveBaseline != nil)
            if let workingSource { session.applyCommittedSource(workingSource, to: tab.id) }
            let current = try #require(session.tabs.selectedTab)
            return try Editor(session: session, window: window, tab: current, file: file)
        }

        func expectDraft(for editor: Editor, source: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let draft = try #require(editor.session.tabs.recoveryDraft(for: editor.id), sourceLocation: sourceLocation)
            #expect(Data(draft.source.utf8) == Data(source.utf8), sourceLocation: sourceLocation)
            await queue.waitForCurrentWorker()
            let checkpoints = try await recovery.drafts()
            #expect(checkpoints == [draft], sourceLocation: sourceLocation)
            #expect(checkpoints.first.map { Data($0.source.utf8) } == Data(source.utf8), sourceLocation: sourceLocation)
        }
    }

    private static func canonicalPath(_ url: URL) -> String? {
        guard let path = realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    private func withFixture(_ test: @MainActor (Fixture) async throws -> Void) async throws {
        // Avoid the /var alias: the real file readers reject symlink ancestors.
        let path = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let directory = URL(filePath: path, directoryHint: .isDirectory)
            .appending(path: "hazakura-history-restore-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if Self.canonicalPath(directory) == directory.path { try? FileManager.default.removeItem(at: directory) }
        }
        let files = Fixture(directory: directory)
        do {
            try await test(files)
            await files.queue.waitForCurrentWorker()
        } catch {
            await files.queue.waitForCurrentWorker()
            throw error
        }
    }
}
