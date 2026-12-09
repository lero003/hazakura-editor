import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceFileDropTests {
    @Test(arguments: [false, true])
    func opensExactBytesWithoutChangingTheDisk(hasRecovery: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let bytes = Data([0xEF, 0xBB, 0xBF]) + Data("名前=合成\r\n次の行\n".utf8)
        try bytes.write(to: fixture.file, options: .withoutOverwriting)
        let queue = hasRecovery ? RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: fixture.recovery)) : nil
        let session = WorkspaceSession(source: "元のタブ", recovery: queue)
        let window = makeWindow()
        session.window = window
        let previous = try #require(session.tabs.selectedID)
        try #require(session.requestDroppedFile(fixture.file, from: previous))
        let request = try #require(session.openRequest)
        #expect(session.isBusy)
        #expect(!session.requestDroppedFile(fixture.file, from: previous))
        await session.readDroppedFile(request)
        let tab = try #require(session.tabs.selectedTab)
        #expect(tab.id != previous)
        #expect(tab.isReadOnly == !hasRecovery)
        #expect((tab.originalSaveBaseline != nil) == hasRecovery)
        let snapshot = try #require(tab.originalSaveBaseline ?? tab.selectedFile)
        #expect(snapshot.hasObservedParent == hasRecovery)
        #expect(tab.document.source.utf8.elementsEqual("名前=合成\r\n次の行\n".utf8))
        #expect(session.tabs.recoveryDraft(for: tab.id) == nil)
        #expect(try Data(contentsOf: fixture.file) == bytes)
        #expect(!session.isBusy)
        withExtendedLifetime(window) {}
    }

    @Test func aFullWorkspaceCanReturnToAnOpenOriginalButCannotAddAnotherTab() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = DraftRecoveryStore(directory: fixture.recovery)
        let queue = RecoveryCheckpointQueue(store: store)
        let bytes = Data("原本\r\n".utf8)
        try bytes.write(to: fixture.file, options: .withoutOverwriting)
        let other = fixture.folder.appending(path: "別の原稿.md")
        let otherBytes = Data("別の原稿\n".utf8)
        try otherBytes.write(to: other, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "元のタブ", recovery: queue)
        let window = makeWindow()
        defer { withExtendedLifetime(window) {} }
        session.window = window
        let initial = try #require(session.tabs.selectedID)
        try #require(session.requestDroppedFile(fixture.file, from: initial))
        await session.readDroppedFile(try #require(session.openRequest))
        let original = try #require(session.tabs.selectedTab)
        let baseline = try #require(original.originalSaveBaseline)
        let draft = "手元の未保存原稿\r\n"
        session.applyCommittedSource(draft, to: original.id)
        await queue.waitForCurrentWorker()
        let checkpoint = try #require(session.tabs.recoveryDraft(for: original.id))
        for _ in session.tabs.tabs.count..<ScratchTabs.limit { session.newTab() }
        session.selectTab(initial)
        let ids = session.tabs.tabs.map(\.id)
        #expect(ids.count == ScratchTabs.limit)

        let acceptedOther = session.requestDroppedFile(other, from: initial)
        try #require(acceptedOther, "A full workspace can inspect the drop, then explain why a new tab cannot open.")
        await session.readDroppedFile(try #require(session.openRequest))
        #expect(session.fileNotice?.contains("別のタブを閉じて") == true)
        #expect(session.tabs.selectedID == initial)
        #expect(session.tabs.tabs.map(\.id) == ids)

        let addition = Data("外部から追記\n".utf8)
        let handle = try FileHandle(forWritingTo: fixture.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: addition)
        try handle.close()
        try #require(session.requestDroppedFile(fixture.file, from: initial))
        await session.readDroppedFile(try #require(session.openRequest))
        #expect(session.tabs.selectedID == original.id)
        #expect(session.tabs.tabs.map(\.id) == ids)
        #expect(session.tabs.selectedTab?.document.source == draft)
        #expect(session.tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
        #expect(session.reopenedDiskChange != nil)
        #expect(session.comparisonRequestID == nil)
        #expect(session.tabs.recoveryDraft(for: original.id) == checkpoint)
        #expect(try await store.drafts() == [checkpoint])
        #expect(try Data(contentsOf: fixture.file) == bytes + addition)
        #expect(try Data(contentsOf: other) == otherBytes)
        #expect(!session.isBusy)
    }

    @Test func leavesTheExistingTabAndDiskUnchangedWhenTheDroppedLineExceedsTheEditorLimit() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let bytes = Data(String(repeating: "x", count: EditorSourceAdmission.maximumParagraphBytes + 1).utf8)
        try bytes.write(to: fixture.file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "元のタブ")
        let window = makeWindow()
        session.window = window
        let previous = try #require(session.tabs.selectedID)
        try #require(session.requestDroppedFile(fixture.file, from: previous))
        await session.readDroppedFile(try #require(session.openRequest))
        #expect(session.tabs.selectedID == previous)
        #expect(session.tabs.tabs.count == 1)
        #expect(session.fileNotice?.contains("1 MiB") == true)
        #expect(try Data(contentsOf: fixture.file) == bytes)
        #expect(!session.isBusy)
        withExtendedLifetime(window) {}
    }

    @Test func rejectsNonTextAndStaleDropTargetsWithoutChangingTheOpenTab() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data("%PDF-1.7\nNot a draft\n".utf8).write(to: fixture.file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "元のタブ")
        let window = makeWindow()
        session.window = window
        let previous = try #require(session.tabs.selectedID)
        #expect(!session.requestDroppedFile(fixture.file, from: UUID()))
        #expect(!session.requestDroppedFile(try #require(URL(string: "file://outside.invalid/draft")), from: previous))
        session.tabs.setComposing(true, in: previous)
        #expect(!session.requestDroppedFile(fixture.file, from: previous))
        session.tabs.setComposing(false, in: previous)
        try #require(session.requestDroppedFile(fixture.file, from: previous))
        await session.readDroppedFile(try #require(session.openRequest))
        #expect(session.tabs.selectedID == previous && session.tabs.tabs.count == 1)
        #expect(session.fileNotice?.contains("PDF") == true)
        #expect(!session.isBusy)
        withExtendedLifetime(window) {}
    }

    @Test(arguments: [false, true])
    func cancelsPendingOrReadingDropWhenHostChanges(alreadyReading: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data("合成文".utf8).write(to: fixture.file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "元のタブ")
        let oldWindow = makeWindow()
        let newWindow = makeWindow()
        session.window = oldWindow
        let previous = try #require(session.tabs.selectedID)
        try #require(session.requestDroppedFile(fixture.file, from: previous))
        let request = try #require(session.openRequest)
        if !alreadyReading { session.window = newWindow }
        var enteredReader = false
        await session.readDroppedFile(request) { url in
            enteredReader = true
            #expect(session.cancellableOpenReadID == request)
            session.window = newWindow
            #expect(session.isFinishingCancelledOpen)
            #expect(!session.requestDroppedFile(url, from: previous))
            return try await SelectedTextFile.read(from: url)
        }
        #expect(enteredReader == alreadyReading)
        #expect(session.tabs.selectedID == previous && session.tabs.tabs.count == 1)
        #expect(session.fileNotice == nil && !session.isBusy)
        withExtendedLifetime((oldWindow, newWindow)) {}
    }

    @Test func opensFromTheEmptyWorkspaceAndSavesOnlyOnRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let bom = Data([0xEF, 0xBB, 0xBF])
        try (bom + Data("合成\r\n原稿\n".utf8)).write(to: fixture.file, options: .withoutOverwriting)
        let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: fixture.recovery))
        let session = WorkspaceSession(source: "元のタブ", recovery: queue)
        let window = makeWindow()
        session.window = window
        session.prepareTabClose()
        try #require(session.tabs.tabs.isEmpty)
        try #require(session.requestDroppedFile(fixture.file, from: nil))
        await session.readDroppedFile(try #require(session.openRequest))
        let tab = try #require(session.tabs.selectedTab)
        let edited = "編集した合成\r\n原稿\n"
        session.applyCommittedSource(edited, to: tab.id)
        #expect(try Data(contentsOf: fixture.file) == bom + Data("合成\r\n原稿\n".utf8))
        await (try #require(session.requestOriginalSave())).value
        #expect(try Data(contentsOf: fixture.file) == bom + Data(edited.utf8))
        #expect(session.tabs.recoveryDraft(for: tab.id) == nil)
        withExtendedLifetime(window) {}
    }

    @Test(arguments: [false, true])
    func ignoresReadResultAfterCancellationOrCompositionStarts(startsComposition: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data("合成文".utf8).write(to: fixture.file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "元のタブ")
        let window = makeWindow()
        session.window = window
        let previous = try #require(session.tabs.selectedID)
        try #require(session.requestDroppedFile(fixture.file, from: previous))
        let request = try #require(session.openRequest)
        await session.readDroppedFile(request) { url in
            #expect(session.cancellableOpenReadID == request)
            if startsComposition {
                session.tabs.setComposing(true, in: previous)
            } else {
                session.cancelOpenRead(request)
                #expect(session.isFinishingCancelledOpen)
            }
            #expect(!session.requestDroppedFile(url, from: previous))
            return try await SelectedTextFile.read(from: url)
        }
        #expect(session.tabs.selectedID == previous && session.tabs.tabs.count == 1)
        #expect(!session.isBusy && session.tabs.isComposing == startsComposition)
        withExtendedLifetime(window) {}
    }

    private func makeWindow() -> NSWindow {
        NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    }

    private struct Fixture {
        let folder: URL
        var file: URL { folder.appending(path: "Makefile") }
        var recovery: URL { folder.appending(path: "recovery", directoryHint: .isDirectory) }

        init() throws {
            let resolved = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
            let path = try #require(resolved)
            defer { free(path) }
            folder = URL(filePath: String(cString: path), directoryHint: .isDirectory)
                .appending(path: "hazakura-file-drop-\(UUID())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
        }

        func remove() {
            let resolved = folder.resolvingSymlinksInPath()
            if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
        }
    }
}
