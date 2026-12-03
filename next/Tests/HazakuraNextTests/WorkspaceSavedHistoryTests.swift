import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceSavedHistoryTests {
    @Test func menuRequiresAStoreAndAnEditableOriginalButPresentationRequiresAVisibleKeyWindow() async throws {
        try await withFixture { fixture in
            let session = fixture.makeSession()
            #expect(session.canRequestSavedHistory == false, "An unsaved tab has no confirmed original.")
            session.requestSavedHistory()
            #expect(session.savedHistoryPanel == nil)

            session.requestOpen()
            let open = try #require(session.openRequest)
            await session.openSelectedFile(open, read: { _ in try await SelectedTextFile.read(from: fixture.file) })
            try #require(session.tabs.selectedTab?.isReadOnly == true)
            #expect(session.canRequestSavedHistory == false)
            session.requestSavedHistory()
            #expect(session.savedHistoryPanel == nil)

            let withoutStore = fixture.makeSession(injectHistory: false)
            _ = try await openForEditing(fixture.file, in: withoutStore)
            #expect(withoutStore.canRequestSavedHistory == false)
            withoutStore.requestSavedHistory()
            #expect(withoutStore.savedHistoryPanel == nil)

            _ = try await openForEditing(fixture.file, in: session)
            let window = try #require(session.window as? HistoryWindow)
            for (visible, key) in [(false, true), (true, false), (true, true)] {
                window.reportsVisible = visible
                window.reportsKey = key
                #expect(session.canRequestSavedHistory)
                session.requestSavedHistory()
                #expect((session.savedHistoryPanel != nil) == (visible && key))
            }
            session.window = nil
            #expect(session.savedHistoryPanel == nil)
            #expect(!session.canRequestSavedHistory, "Detaching the window drops the selected original access.")
            #expect(FileManager.default.fileExists(atPath: fixture.historyDirectory.path) == false,
                    "Opening the history panel must not record a version.")
        }
    }

    @Test func explicitRecordPersistsTheSavedBaselineAndComparesItToTheDirtyEditorWithoutChanges() async throws {
        try await withFixture { fixture in
            let session = fixture.makeSession()
            let id = try await openForEditing(fixture.file, in: session)
            let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
            let dirtySource = "# 合成原稿\r\n改稿 e\u{301} 🌸\n"
            session.applyCommittedSource(dirtySource, to: id)
            let dirty = try #require(session.tabs.selectedTab)
            let draft = try #require(session.tabs.recoveryDraft(for: id))
            await fixture.queue.waitForCurrentWorker()
            try #require(try await fixture.recovery.drafts() == [draft])

            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel)
            #expect(try await session.loadSavedHistory(panel.id, earlierFiles: false) == [])
            let manifest = fixture.historyDirectory.appending(path: "versions.manifest")
            #expect(FileManager.default.fileExists(atPath: manifest.path) == false)

            let recorded = try #require(try await session.recordSavedHistory(panel.id))
            #expect(Data(recorded.source.utf8) == Data(Fixture.savedSource.utf8))
            let key = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: baseline.version)
            let reopened = SavedVersionHistoryStore(directory: fixture.historyDirectory)
            #expect(try await reopened.versions(for: key) == [recorded])
            #expect(try await session.loadSavedHistory(panel.id, earlierFiles: false) == [recorded])

            let diff = try #require(try await session.compareSavedHistory(recorded.id, earlierFiles: false, for: panel.id))
            let expected = try await LineDiff.compare(before: Fixture.savedSource, after: dirtySource)
            #expect(diff == expected, "The saved entry is the before side and the current committed editor is the after side.")
            session.dismissSavedHistory(panel.id)
            #expect(session.savedHistoryPanel == nil)
            #expect(session.isBusy == false)
            #expect(session.tabs.selectedID == id)
            #expect(session.tabs.selectedTab?.document.revision == dirty.document.revision)
            #expect(session.tabs.selectedTab.map { Data($0.document.source.utf8) } == Data(dirtySource.utf8))
            #expect(session.tabs.selectedTab?.isDirty == true)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.recoveryDrafts == [draft])
            await fixture.queue.waitForCurrentWorker()
            #expect(try await fixture.recovery.drafts() == [draft])
            #expect(try Data(contentsOf: fixture.file) == Fixture.savedBytes)
        }
    }

    @Test func removingOneExactSavedVersionPreservesOtherHistoryAndTheDirtyEditor() async throws {
        try await withFixture { fixture in
            let earlierVersion = try await SelectedTextFile.read(from: fixture.file).version
            let earlierKey = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: earlierVersion)
            let earlier = try await fixture.history.record(Fixture.savedSource, for: earlierKey, at: .distantPast)
            // Keep the earlier file alive so the replacement cannot reuse its identity.
            let moved = fixture.directory.appending(path: "previous.md")
            try FileManager.default.moveItem(at: fixture.file, to: moved)
            try Fixture.savedBytes.write(to: fixture.file, options: .withoutOverwriting)

            let session = fixture.makeSession()
            let id = try await openForEditing(fixture.file, in: session)
            let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
            let key = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: baseline.version)
            try #require(key != earlierKey)
            let retained = try await fixture.history.record("一つ前の保存版\n", for: key, at: .distantPast)
            let target = try await fixture.history.record(Fixture.savedSource, for: key, at: .distantPast)
            let dirtySource = "# 合成原稿\r\n未保存 e\u{301} 🌸\n"
            session.applyCommittedSource(dirtySource, to: id)
            let draft = try #require(session.tabs.recoveryDraft(for: id))
            await fixture.queue.waitForCurrentWorker()
            try #require(try await fixture.recovery.drafts() == [draft])

            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel)
            try #require(try await session.loadSavedHistory(panel.id, earlierFiles: false) == [target, retained])
            try #require(try await session.loadSavedHistory(panel.id, earlierFiles: true) == [earlier])
            #expect(try await session.removeSavedHistory(earlier.id, for: panel.id) == false)
            #expect(try await session.removeSavedHistory(target.id, for: panel.id) == true)
            #expect(try await session.removeSavedHistory(target.id, for: panel.id) == false)

            session.dismissSavedHistory(panel.id)
            session.requestSavedHistory()
            let fresh = try #require(session.savedHistoryPanel)
            try #require(fresh.id != panel.id)
            #expect(try await session.removeSavedHistory(retained.id, for: panel.id) == nil)
            #expect(try await session.loadSavedHistory(fresh.id, earlierFiles: false) == [retained])
            let reopened = SavedVersionHistoryStore(directory: fixture.historyDirectory)
            #expect(try await reopened.versions(for: key) == [retained])
            #expect(try await reopened.versions(for: earlierKey) == [earlier])

            let after = try #require(session.tabs.selectedTab)
            #expect(after.id == id && after.isDirty)
            #expect(after.document.revision == draft.revision)
            #expect(Data(after.document.source.utf8) == Data(dirtySource.utf8))
            #expect(after.originalSaveBaseline?.version == baseline.version)
            #expect(after.originalSaveBaseline?.originalBytes == baseline.originalBytes)
            #expect(session.tabs.recoveryDrafts == [draft])
            await fixture.queue.waitForCurrentWorker()
            #expect(try await fixture.recovery.drafts() == [draft])
            #expect(try Data(contentsOf: fixture.file) == Fixture.savedBytes)
            #expect(try Data(contentsOf: moved) == Fixture.savedBytes)
        }
    }

    enum PanelInvalidation: CaseIterable, Sendable { case newRevision, dismissed }

    @Test(arguments: PanelInvalidation.allCases)
    func invalidPanelsCannotLoadRecordOrCompare(_ invalidation: PanelInvalidation) async throws {
        try await withFixture { fixture in
            let session = fixture.makeSession()
            let id = try await openForEditing(fixture.file, in: session)
            let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
            let key = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: baseline.version)
            let existing = try await fixture.history.record("以前の保存版\n", for: key, at: .distantPast)
            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel)
            try #require(try await session.loadSavedHistory(panel.id, earlierFiles: false) == [existing])

            switch invalidation {
            case .newRevision: session.applyCommittedSource("別の確定版\n", to: id)
            case .dismissed: session.dismissSavedHistory(panel.id)
            }
            await fixture.queue.waitForCurrentWorker()
            let checkpoints = try await fixture.recovery.drafts()
            #expect(session.savedHistoryPanel == nil)
            #expect(try await session.loadSavedHistory(panel.id, earlierFiles: false) == nil)
            #expect(try await session.recordSavedHistory(panel.id) == nil)
            #expect(try await session.compareSavedHistory(existing.id, earlierFiles: false, for: panel.id) == nil)
            #expect(try await fixture.history.versions(for: key) == [existing])
            #expect(try await fixture.recovery.drafts() == checkpoints)
            #expect(try Data(contentsOf: fixture.file) == Fixture.savedBytes)

            session.requestSavedHistory()
            let fresh = try #require(session.savedHistoryPanel)
            #expect(fresh.id != panel.id)
            #expect(try await session.loadSavedHistory(fresh.id, earlierFiles: false) == [existing])
        }
    }

    @Test func cancelledRecordDoesNotWriteAndLeavesThePanelUsable() async throws {
        try await withFixture { fixture in
            let session = fixture.makeSession()
            _ = try await openForEditing(fixture.file, in: session)
            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel)
            // This main-actor task cannot begin until the test suspends after cancelling it.
            let record = Task { @MainActor in try await session.recordSavedHistory(panel.id) }
            record.cancel()
            await #expect(throws: CancellationError.self) { try await record.value }
            #expect(try await session.loadSavedHistory(panel.id, earlierFiles: false) == [])
            #expect(try Data(contentsOf: fixture.file) == Fixture.savedBytes)
        }
    }

    @Test func previousFileHistoryRequiresTheExplicitReadAndDoesNotRebind() async throws {
        try await withFixture { fixture in
            let previousVersion = try await SelectedTextFile.read(from: fixture.file).version
            let previousKey = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: previousVersion)
            let previous = try await fixture.history.record(Fixture.savedSource, for: previousKey, at: .distantPast)
            // Keep the original object alive at another path so a new file cannot reuse its identity.
            let moved = fixture.directory.appending(path: "previous.md")
            try FileManager.default.moveItem(at: fixture.file, to: moved)
            let replacementSource = "同じ場所の別原稿\n"
            let replacementBytes = Data(replacementSource.utf8)
            try replacementBytes.write(to: fixture.file, options: .withoutOverwriting)

            let session = fixture.makeSession()
            _ = try await openForEditing(fixture.file, in: session)
            let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
            let replacementKey = try SavedVersionHistory.DocumentKey(exactFileURL: fixture.file, version: baseline.version)
            try #require(replacementKey != previousKey)
            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel)
            #expect(try await session.loadSavedHistory(panel.id, earlierFiles: false) == [])
            #expect(try await session.compareSavedHistory(previous.id, earlierFiles: false, for: panel.id) == nil)
            #expect(try await session.loadSavedHistory(panel.id, earlierFiles: true) == [previous])
            let diff = try #require(try await session.compareSavedHistory(previous.id, earlierFiles: true, for: panel.id))
            let expected = try await LineDiff.compare(before: Fixture.savedSource, after: replacementSource)
            #expect(diff == expected)
            #expect(try await session.loadSavedHistory(panel.id, earlierFiles: false) == [])
            #expect(try await fixture.history.versions(for: previousKey) == [previous])
            #expect(try await fixture.history.versions(for: replacementKey).isEmpty)
            #expect(session.tabs.selectedTab?.isDirty == false)
            #expect(try await fixture.recovery.drafts().isEmpty)
            #expect(try Data(contentsOf: fixture.file) == replacementBytes)
            #expect(try Data(contentsOf: moved) == Fixture.savedBytes)
        }
    }

    @Test func automaticBackupCapturesOnlyCommittedDirtyEditsAndLeavesOriginalIntact() async throws {
        try await withFixture { fixture in
            let domain = "dev.hazakura.editor.test.auto-backup." + UUID().uuidString
            defer { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }
            let prefs = try #require(AppearancePreferenceStore(suiteName: domain))
            var choices = WritingOptions()
            choices.automaticBackups = true
            prefs.saveWritingOptions(choices)
            let session = WorkspaceSession(source: "", recovery: fixture.queue, appearanceStore: prefs,
                                           savedVersionHistoryStore: fixture.history)
            session.window = fixture.window
            let id = try await openForEditing(fixture.file, in: session)
            #expect(session.fullPath(for: id) == fixture.file.path)
            await session.checkpointAutomaticBackup()
            session.applyCommittedSource("未保存の原稿", to: id)
            session.tabs.setComposing(true, in: id)
            await session.checkpointAutomaticBackup()
            #expect(!FileManager.default.fileExists(atPath: fixture.historyDirectory.appending(path: "automatic.manifest").path))
            session.tabs.setComposing(false, in: id)
            await session.checkpointAutomaticBackup()
            await session.checkpointAutomaticBackup()
            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel)
            let list = try #require(try await session.loadSavedHistory(panel.id, earlierFiles: false, automatic: true))
            #expect(list.map(\.source) == ["未保存の原稿"])
            #expect(try Data(contentsOf: fixture.file) == Fixture.savedBytes)
        }
    }

    private func openForEditing(_ file: URL, in session: WorkspaceSession) async throws -> UUID {
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { _ in
            SelectedOpenAccess(url: file, needsStop: false)
        })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil && tab.isReadOnly == false)
        return tab.id
    }

    private func withFixture(_ test: (Fixture) async throws -> Void) async throws {
        let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonical)
        defer { free(resolved) }
        let directory = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-workspace-history-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            let checked = directory.resolvingSymlinksInPath()
            if checked.path == directory.path { try? FileManager.default.removeItem(at: checked) }
        }
        let fixture = try Fixture(directory: directory)
        try await test(fixture)
        await fixture.queue.waitForCurrentWorker()
    }

    private final class HistoryWindow: NSWindow {
        var reportsVisible = true
        var reportsKey = true
        override var isVisible: Bool { reportsVisible }
        override var isKeyWindow: Bool { reportsKey }
    }

    @MainActor
    private struct Fixture {
        static let savedSource = "# 合成原稿\r\n保存版 o\u{308}\r\n"
        static let savedBytes = Data([0xEF, 0xBB, 0xBF]) + Data(savedSource.utf8)

        let directory: URL
        let file: URL
        let historyDirectory: URL
        let history: SavedVersionHistoryStore
        let recovery: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue
        let window = HistoryWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                                   styleMask: [.titled], backing: .buffered, defer: true)

        init(directory: URL) throws {
            self.directory = directory
            file = directory.appending(path: "synthetic.md")
            try Self.savedBytes.write(to: file, options: .withoutOverwriting)
            historyDirectory = directory.appending(path: "history", directoryHint: .isDirectory)
            history = SavedVersionHistoryStore(directory: historyDirectory)
            recovery = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            queue = RecoveryCheckpointQueue(store: recovery)
        }

        func makeSession(injectHistory: Bool = true) -> WorkspaceSession {
            let session = WorkspaceSession(source: "別の合成下書き", recovery: queue,
                                           savedVersionHistoryStore: injectHistory ? history : nil)
            session.window = window
            return session
        }
    }
}
