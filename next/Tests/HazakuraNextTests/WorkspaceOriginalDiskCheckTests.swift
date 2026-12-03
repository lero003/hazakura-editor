import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceOriginalDiskCheckTests {
    @Test(arguments: [false, true])
    func checkOffersComparisonOfTheCapturedDiskBytesWithoutChangingTheDraft(dirty: Bool) async throws {
        try await withOriginal { fixture, tab in
            let session = fixture.session
            let source = dirty ? "# 手元の推敲\r\n" : fixture.originalSource
            if dirty { session.applyCommittedSource(source, to: tab.id) }
            await fixture.queue.waitForCurrentWorker()
            let draft = session.tabs.recoveryDraft(for: tab.id)
            let revision = try #require(session.tabs.selectedTab?.document.revision)
            let tabIDs = session.tabs.tabs.map(\.id)
            let baseline = try #require(tab.originalSaveBaseline)
            try #require((draft != nil) == dirty)

            let externalAppend = Data("外部からの追記\r\n".utf8)
            try fixture.append(externalAppend)
            let observed = try await SelectedTextFile.read(from: fixture.file)
            try #require(observed.identity == baseline.identity)
            try #require(observed.originalBytes == baseline.originalBytes + externalAppend)
            #expect(session.reopenedDiskChange == nil, "External edits alone must not trigger a check.")

            try await check(fixture)

            let change = try #require(session.reopenedDiskChange)
            #expect(session.fileNotice != nil)
            #expect(session.selectedOriginalSaveConflict == nil, "A check is not a save attempt.")
            #expect(session.tabs.selectedID == tab.id && session.tabs.tabs.map(\.id) == tabIDs)
            #expect(session.tabs.selectedTab?.document.revision == revision)
            #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
            #expect(session.tabs.selectedTab?.isDirty == dirty)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await fixture.recovery.drafts() == (draft.map { [$0] } ?? []))
            #expect(try Data(contentsOf: fixture.file) == observed.originalBytes)

            // The explicit comparison must use the bytes from the check, not this later version.
            let laterAppend = Data("確認後に加わった追記\n".utf8)
            try fixture.append(laterAppend)
            session.requestReopenedDiskComparison(change.id)
            let comparisonID = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(comparisonID, using: unexpectedPicker)
            let report = try #require(session.comparisonReport)
            #expect(report.id == comparisonID)
            #expect(report.initialSheetDiffPair == .baselineToDisk)
            #expect(report.comparison.diskStatus == .modified)
            #expect(report.comparison.baseline.version == baseline.version)
            #expect(report.comparison.baseline.originalBytes == baseline.originalBytes)
            #expect(report.comparison.disk.originalBytes == observed.originalBytes)
            #expect(report.comparison.draftSource.utf8.elementsEqual(source.utf8))
            session.dismissOriginalComparison(comparisonID)

            #expect(try Data(contentsOf: fixture.file) == observed.originalBytes + laterAppend)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.selectedTab?.isDirty == dirty)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await fixture.recovery.drafts() == (draft.map { [$0] } ?? []))
        }
    }

    @Test(arguments: [false, true])
    func paneComparisonReadsOnlyTheSelectedOriginalWithoutAPicker(replaced: Bool) async throws {
        try await withOriginal { fixture, tab in
            let session = fixture.session
            let baseline = try #require(tab.originalSaveBaseline)
            let source = "# 手元だけの推敲\r\n"
            session.applyCommittedSource(source, to: tab.id)
            await fixture.queue.waitForCurrentWorker()
            let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
            let tabIDs = session.tabs.tabs.map(\.id)
            let append = Data("外部からの追記\n".utf8)
            let updatedBytes = baseline.originalBytes + append
            if replaced {
                try updatedBytes.write(to: fixture.file, options: .atomic)
            } else {
                try fixture.append(append)
            }
            let observed = try await SelectedTextFile.read(from: fixture.file)
            try #require((observed.identity != baseline.identity) == replaced)
            try #require(observed.originalBytes == updatedBytes)

            session.workspacePreviewLayoutChanged(width: 900)
            session.requestOriginalComparison(fromPane: try #require(session.markdownPreviewRevision))
            let request = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(request, using: unexpectedPicker)

            #expect(session.comparisonRequestID == nil && session.comparisonReport == nil)
            if replaced {
                #expect(session.paneComparisonReport == nil)
                #expect(session.fileNotice != nil)
            } else {
                let report = try #require(session.paneComparisonReport)
                #expect(report.id == request)
                #expect(report.comparison.diskStatus == .modified)
                #expect(report.comparison.baseline.version == baseline.version)
                #expect(report.comparison.disk.version == observed.version)
                #expect(report.comparison.disk.originalBytes == updatedBytes)
                #expect(report.comparison.draftSource == source)
                #expect(report.initialPaneDiffPair == .diskToDraft)
                let sides = report.initialPaneDiffPair.sources(in: report.comparison)
                #expect(sides.before.utf8.elementsEqual(observed.source.utf8))
                #expect(sides.after.utf8.elementsEqual(source.utf8))
            }
            #expect(session.tabs.selectedID == tab.id && session.tabs.tabs.map(\.id) == tabIDs)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.selectedTab?.document.source == source)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await fixture.recovery.drafts() == [draft])
            #expect(try Data(contentsOf: fixture.file) == updatedBytes)
        }
    }

    @Test(arguments: [false, true])
    func equalDiskBytesReportUnchangedEvenWhenMetadataOrTheDraftDiffers(dirty: Bool) async throws {
        try await withOriginal { fixture, tab in
            let session = fixture.session
            if dirty { session.applyCommittedSource("手元だけの推敲\r\n", to: tab.id) }
            await fixture.queue.waitForCurrentWorker()
            let draft = session.tabs.recoveryDraft(for: tab.id)
            let baseline = try #require(tab.originalSaveBaseline)
            let attributes = try FileManager.default.attributesOfItem(atPath: fixture.file.path)
            let modification = try #require(attributes[.modificationDate] as? Date)
            // Setting mtime before birth time can change birth time on macOS.
            try FileManager.default.setAttributes([.modificationDate: modification.addingTimeInterval(60)],
                                                  ofItemAtPath: fixture.file.path)
            let touched = try await SelectedTextFile.read(from: fixture.file)
            try #require(touched.version.identifiesSameObject(as: baseline.version) && touched.version != baseline.version)
            try #require(touched.originalBytes == baseline.originalBytes)

            try await check(fixture)

            #expect(session.reopenedDiskChange == nil)
            #expect(session.fileNotice?.contains("最後に確認した保存版と同じです") == true)
            #expect(session.tabs.selectedID == tab.id)
            #expect(session.tabs.selectedTab?.isDirty == dirty)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await fixture.recovery.drafts() == (draft.map { [$0] } ?? []))
            #expect(try Data(contentsOf: fixture.file) == baseline.originalBytes)
        }
    }

    @Test func replacementWithIdenticalBytesCannotBeReportedAsUnchanged() async throws {
        try await withOriginal { fixture, tab in
            let session = fixture.session
            let baseline = try #require(tab.originalSaveBaseline)
            try baseline.originalBytes.write(to: fixture.file, options: .atomic)
            let replacement = try await SelectedTextFile.read(from: fixture.file)
            try #require(replacement.identity != baseline.identity)
            try #require(replacement.originalBytes == baseline.originalBytes)

            try await check(fixture)

            #expect(session.reopenedDiskChange == nil)
            #expect(session.fileNotice?.contains("確認できません") == true)
            #expect(session.tabs.selectedID == tab.id)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(try Data(contentsOf: fixture.file) == replacement.originalBytes)
        }
    }

    @Test func savingAfterACheckStillConflictsWithTheDiskVersionItObserved() async throws {
        try await withOriginal { fixture, tab in
            let session = fixture.session
            session.applyCommittedSource("# 保存したい手元の推敲\r\n", to: tab.id)
            await fixture.queue.waitForCurrentWorker()
            let draft = try #require(session.tabs.recoveryDraft(for: tab.id))
            let baseline = try #require(tab.originalSaveBaseline)
            let append = Data("保存前からある外部変更\n".utf8)
            try fixture.append(append)

            try await check(fixture)
            try #require(session.reopenedDiskChange != nil)
            #expect(session.selectedOriginalSaveConflict == nil)
            // Do not change the disk again: saving must refuse the exact version the check saw.
            let save = try #require(session.requestOriginalSave())
            await save.value

            #expect(session.selectedOriginalSaveConflict != nil)
            #expect(session.tabs.selectedID == tab.id && session.tabs.selectedTab?.isDirty == true)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(session.tabs.recoveryDraft(for: tab.id) == draft)
            #expect(try await fixture.recovery.drafts() == [draft])
            #expect(try Data(contentsOf: fixture.file) == baseline.originalBytes + append)
        }
    }

    enum Invalidation: CaseIterable {
        case cancelRequest, selectionRoundTrip, laterEdit, windowRebound
    }

    @Test(arguments: Invalidation.allCases)
    func delayedReadCannotPublishAfterItsTargetIsInvalidated(_ invalidation: Invalidation) async throws {
        try await withOriginal { fixture, tab in
            let session = fixture.session
            let otherID = try #require(session.tabs.tabs.first { $0.id != tab.id }?.id)
            let baseline = try #require(tab.originalSaveBaseline)
            let append = Data("遅れて返るディスク版\n".utf8)
            try fixture.append(append)
            session.requestOriginalDiskCheck()
            let request = try #require(session.comparisonRequestID)
            let began = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            defer { began.continuation.finish(); release.continuation.finish() }
            let operation = Task {
                defer { began.continuation.finish() }
                await session.readOriginalComparison(request, using: unexpectedPicker, compare: { opened, disk, draft in
                    Issue.record("Checking the disk must not calculate a comparison.")
                    return OriginalFileComparison(baseline: opened, disk: disk, draftSource: draft)
                }, readLatest: { url, opened in
                    #expect(url == fixture.file && opened.version == baseline.version)
                    let disk = try await SelectedTextFile.readLatest(from: url, matching: opened)
                    #expect(disk.originalBytes == baseline.originalBytes + append)
                    began.continuation.yield(())
                    for await _ in release.stream {}
                    return disk
                })
            }
            var start = began.stream.makeAsyncIterator()
            let readStarted = await start.next() != nil
            #expect(readStarted, "The retained read must reach the gate with valid changed bytes.")
            if readStarted {
                #expect(session.isBusy && session.canCheckOriginalDisk == false)
                switch invalidation {
                case .cancelRequest:
                    session.cancelOriginalComparison(request)
                case .selectionRoundTrip:
                    // Simulate native/model selection callbacks while the UI action is disabled.
                    let moved = session.tabs.select(otherID)
                    let returned = session.tabs.select(tab.id)
                    #expect(moved && returned)
                case .laterEdit:
                    session.applyCommittedSource("確認中に確定した推敲\n", to: tab.id)
                case .windowRebound:
                    session.window = nil
                    session.window = fixture.window
                }
                #expect(session.isFinishingCancelledComparison && session.isBusy)
                session.requestOriginalDiskCheck()
                #expect(session.comparisonRequestID == nil, "The old read still owns the operation slot.")
            }
            release.continuation.finish()
            await operation.value

            #expect(session.comparisonRequestID == nil && session.isBusy == false)
            #expect(session.reopenedDiskChange == nil)
            #expect(session.comparisonReport == nil && session.paneComparisonReport == nil)
            #expect(session.fileNotice == nil, "An invalidated read must not publish any result.")
            #expect(session.canCheckOriginalDisk == (invalidation != .windowRebound))
            #expect(session.tabs.selectedID == tab.id)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            if invalidation == .laterEdit {
                #expect(session.tabs.selectedTab?.document.source == "確認中に確定した推敲\n")
            }
            #expect(try Data(contentsOf: fixture.file) == baseline.originalBytes + append)
        }
    }

    private func check(_ fixture: Fixture, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let session = fixture.session
        try #require(session.canCheckOriginalDisk, sourceLocation: sourceLocation)
        session.requestOriginalDiskCheck()
        let id = try #require(session.comparisonRequestID, sourceLocation: sourceLocation)
        await session.readOriginalComparison(id, using: unexpectedPicker)
        #expect(session.comparisonRequestID == nil && session.isBusy == false, sourceLocation: sourceLocation)
        #expect(session.comparisonReport == nil && session.paneComparisonReport == nil,
                "Checking must not present a comparison before explicit consent.", sourceLocation: sourceLocation)
    }

    private func unexpectedPicker(_: SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile? {
        Issue.record("The retained-original check or captured comparison must not open a picker.")
        return nil
    }

    private func withOriginal(_ test: @MainActor (Fixture, ScratchTabs.Tab) async throws -> Void) async throws {
        let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let root = try #require(canonical)
        defer { free(root) }
        let directory = URL(filePath: String(cString: root), directoryHint: .isDirectory)
            .appending(path: "hazakura-original-check-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if let checked = Darwin.realpath(directory.path, nil) {
                defer { free(checked) }
                if String(cString: checked).utf8.elementsEqual(directory.path.utf8) {
                    try? FileManager.default.removeItem(at: directory)
                }
            }
        }
        let fixture = try Fixture(directory: directory)
        let session = fixture.session
        let scratchID = session.tabs.selectedID
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request) { _ in
            SelectedOpenAccess(url: fixture.file, needsStop: false)
        }
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.id != scratchID && tab.isReadOnly == false && tab.originalSaveBaseline != nil)
        do {
            try await test(fixture, tab)
        } catch {
            await fixture.queue.waitForCurrentWorker()
            throw error
        }
        await fixture.queue.waitForCurrentWorker()
    }

    private final class CheckWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    @MainActor
    private struct Fixture {
        let originalSource = "# 合成原稿\r\n次の行\n"
        let file: URL
        let recovery: DraftRecoveryStore
        let queue: RecoveryCheckpointQueue
        let session: WorkspaceSession
        let window = CheckWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                                 styleMask: [.titled], backing: .buffered, defer: true)

        init(directory: URL) throws {
            file = directory.appending(path: "original.md")
            recovery = DraftRecoveryStore(directory: directory.appending(path: "recovery", directoryHint: .isDirectory))
            queue = RecoveryCheckpointQueue(store: recovery)
            session = WorkspaceSession(source: "別の合成原稿", recovery: queue)
            session.window = window
            try Data(("\u{FEFF}" + originalSource).utf8).write(to: file, options: .withoutOverwriting)
        }

        func append(_ bytes: Data) throws {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: bytes)
        }
    }
}
