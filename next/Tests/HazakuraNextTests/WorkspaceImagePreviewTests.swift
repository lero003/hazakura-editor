import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceImagePreviewTests {
    @Test func fileMenuHasASeparateImageCommandAndKeepsCommandOForManuscripts() throws {
        let folder = try makeTemporaryFolder()
        defer { removeTemporaryFolder(folder) }
        let recovery = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: folder))
        let delegate = ScratchApplicationDelegate(source: "原稿", recovery: recovery)
        let fileMenu = try #require(delegate.makeMainMenu().item(withTitle: "ファイル")?.submenu)
        let image = try #require(fileMenu.item(withTitle: "画像を開く…"))
        let manuscript = try #require(fileMenu.item(withTitle: "開く…"))
        #expect(image.target === delegate && image.action != nil && image.action != manuscript.action)
        #expect(image.keyEquivalent.isEmpty)
        #expect(manuscript.keyEquivalent == "o" && manuscript.keyEquivalentModifierMask == [.command])
    }

    @Test func aFullWorkspaceShowsTheImageWithoutChangingTheDraftOrItsSelection() async throws {
        let folder = try makeTemporaryFolder()
        defer { removeTemporaryFolder(folder) }
        let url = folder.appending(path: "挿絵 #%.png")
        let png = try pngBytes()
        try png.write(to: url, options: .withoutOverwriting)
        let store = DraftRecoveryStore(directory: folder.appending(path: "recovery", directoryHint: .isDirectory))
        let recovery = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "初稿", recovery: recovery)
        let window = makeWindow()
        defer { withExtendedLifetime(window) {} }
        session.window = window

        let first = try #require(session.tabs.selectedID)
        for _ in 1..<ScratchTabs.limit { session.newTab() }
        let last = try #require(session.tabs.selectedID)
        let source = "手元の未保存原稿 か\u{3099}\r\n🌸"
        session.applyCommittedSource(source, to: first)
        session.applyCommittedSource("別タブにも未保存の変更\n", to: last)
        session.selectTab(first)
        await recovery.waitForCurrentWorker()
        let before = session.tabs.tabs
        let drafts = session.tabs.recoveryDrafts
        let storedDrafts = try await store.drafts()
        try #require(before.count == ScratchTabs.limit && drafts.count == 2 && storedDrafts.count == 2)
        let editor = try installEditor(in: window, source: source)
        let selection = NSRange(location: 1, length: 4)
        editor.setSelectedRange(selection)
        try #require(editor.selectedRange() == selection)

        try #require(session.canOpenImagePreview)
        session.requestImagePreview()
        let request = try #require(session.imagePreviewRequest)
        #expect(session.isBusy && session.imagePreviewReadingID == nil)
        weak var selectedAccess: SelectedOpenAccess?
        await session.openImagePreview(request.id, select: {
            #expect(session.imagePreviewReadingID == nil)
            let access = SelectedOpenAccess(url: url, needsStop: false)
            selectedAccess = access
            return access
        }, read: { selectedURL in
            #expect(selectedURL == url)
            #expect(selectedAccess != nil)
            #expect(session.imagePreviewReadingID == request.id && session.isBusy)
            return try await LocalImagePreview.read(from: selectedURL)
        })
        let report = try #require(session.imagePreviewReport)
        #expect(report.id == request.id && report.language == request.language)
        #expect(report.name == "挿絵 #%.png" && report.image.width == 3 && report.image.height == 2)
        #expect(session.imagePreviewRequest == nil && session.imagePreviewReadingID == nil)
        #expect(selectedAccess == nil, "The displayed raster must not retain the selection grant.")
        #expect(session.isBusy && session.canOpenImagePreview == false)
        session.dismissImagePreview(UUID())
        #expect(session.imagePreviewReport?.id == request.id)
        session.dismissImagePreview(request.id)
        #expect(session.imagePreviewReport == nil && session.isBusy == false)

        #expect(session.tabs.selectedID == first)
        #expect(session.tabs.tabs.map(\.id) == before.map(\.id))
        for (tab, previous) in zip(session.tabs.tabs, before) {
            #expect(tab.document.revision == previous.document.revision && tab.isDirty == previous.isDirty)
            #expect(tab.document.source.utf8.elementsEqual(previous.document.source.utf8))
        }
        #expect(window.firstResponder === editor && editor.selectedRange() == selection)
        #expect(editor.string.utf8.elementsEqual(source.utf8))
        #expect(session.tabs.recoveryDrafts == drafts)
        await recovery.waitForCurrentWorker()
        #expect(try await store.drafts() == storedDrafts)
        #expect(try Data(contentsOf: url) == png)
    }

    @Test func cancellingThePickerDoesNotReadOrShowAnError() async throws {
        let session = WorkspaceSession(source: "原稿")
        let window = makeWindow()
        defer { withExtendedLifetime(window) {} }
        session.window = window
        session.requestImagePreview()
        let id = try #require(session.imagePreviewRequest?.id)

        await session.openImagePreview(id, select: {
            #expect(session.imagePreviewReadingID == nil)
            return nil
        }, read: { _ in
            Issue.record("A cancelled picker cannot start a read.")
            throw CancellationError()
        })

        #expect(session.imagePreviewRequest == nil && session.imagePreviewReport == nil)
        #expect(session.imagePreviewReadingID == nil && session.imagePreviewNotice == nil)
        #expect(session.canOpenImagePreview && session.isBusy == false)
    }

    enum Suspension: CaseIterable, Sendable { case selection, read }
    enum Invalidation: CaseIterable, Sendable { case dismiss, replaceWindow }

    @Test(arguments: Suspension.allCases, Invalidation.allCases)
    func expiredWorkContinuesToReserveTheSlotButCannotPublish(
        suspension: Suspension, invalidation: Invalidation
    ) async throws {
        let session = WorkspaceSession(source: "原稿")
        let owner = makeWindow()
        let replacement = makeWindow()
        defer { withExtendedLifetime((owner, replacement)) {} }
        session.window = owner
        let url = URL(filePath: "/synthetic/画像.png")
        let preview = try await LocalImagePreview.prepare(pngBytes())
        session.requestImagePreview()
        let id = try #require(session.imagePreviewRequest?.id)
        let (entered, started) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let (release, resume) = AsyncStream.makeStream(of: Void.self)

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                defer { started.finish() }
                await session.openImagePreview(id, select: {
                    if suspension == .selection {
                        started.yield(())
                        for await _ in release {}
                    }
                    return SelectedOpenAccess(url: url, needsStop: false)
                }, read: { _ in
                    if suspension == .read {
                        started.yield(())
                        for await _ in release {}
                    } else {
                        Issue.record("A late picker selection must not start a read.")
                    }
                    return preview
                })
            }
            defer { resume.finish() }
            var events = entered.makeAsyncIterator()
            guard await events.next() != nil else {
                Issue.record("The request did not reach its controlled suspension point.")
                return
            }
            #expect(session.imagePreviewReadingID == (suspension == .read ? id : nil))
            switch invalidation {
            case .dismiss: session.dismissImagePreview(id)
            case .replaceWindow: session.window = replacement
            }
            #expect(session.imagePreviewRequest == nil && session.imagePreviewReport == nil)
            #expect(session.isBusy && session.canOpenImagePreview == false)
            session.requestImagePreview()
            session.requestOpen()
            #expect(session.imagePreviewRequest == nil && session.openRequest == nil)
        }

        #expect(session.imagePreviewReport == nil && session.imagePreviewNotice == nil)
        #expect(session.imagePreviewReadingID == nil && session.isBusy == false)
        try #require(session.canOpenImagePreview)
        session.requestImagePreview()
        let retry = try #require(session.imagePreviewRequest?.id)
        #expect(retry != id)
        await session.openImagePreview(id, select: {
            Issue.record("An expired request must not reopen the picker.")
            return nil
        })
        session.dismissImagePreview(id)
        #expect(session.imagePreviewRequest?.id == retry)
        session.dismissImagePreview(retry)
    }

    @Test func openingAnImageRejectsUncommittedInputAndOtherWindowOperations() throws {
        let source = "原稿"
        let session = WorkspaceSession(source: source)
        #expect(session.canOpenImagePreview == false)
        session.requestImagePreview()
        #expect(session.imagePreviewRequest == nil)

        let window = makeWindow()
        defer { withExtendedLifetime(window) {} }
        session.window = window
        let editor = try installEditor(in: window, source: source)
        let id = try #require(session.tabs.selectedID)
        session.tabs.setComposing(true, in: id)
        #expect(session.canOpenImagePreview == false)
        session.requestImagePreview()
        #expect(session.imagePreviewRequest == nil)
        session.tabs.setComposing(false, in: id)

        editor.setMarkedText("候補", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(session.hasNativeMarkedText && session.tabs.isComposing == false)
        let marked = editor.markedRange()
        let selection = editor.selectedRange()
        #expect(session.canOpenImagePreview == false)
        session.requestImagePreview()
        #expect(session.imagePreviewRequest == nil)
        #expect(editor.hasMarkedText() && editor.markedRange() == marked && editor.selectedRange() == selection)
        #expect(session.tabs.selectedTab?.document.source == source)
        editor.unmarkText()

        window.simulatedSheet = makeWindow()
        #expect(session.canOpenImagePreview == false)
        session.requestImagePreview()
        #expect(session.imagePreviewRequest == nil)
        window.simulatedSheet = nil

        session.requestOpen()
        let other = try #require(session.openRequest)
        #expect(session.canOpenImagePreview == false)
        session.requestImagePreview()
        #expect(session.imagePreviewRequest == nil && session.openRequest == other)
        session.cancelOpen(other)
        #expect(session.canOpenImagePreview)
    }

    @Test func aReadFailureUsesTheRequestLanguageWithoutReplacingTheManuscriptNotice() async throws {
        let folder = try makeTemporaryFolder()
        defer { removeTemporaryFolder(folder) }
        let url = folder.appending(path: "not-an-image.png")
        let bytes = Data("これは画像ではありません".utf8)
        try bytes.write(to: url, options: .withoutOverwriting)
        let domain = "dev.hazakura.image-preview-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let appearance = try #require(AppearancePreferenceStore(suiteName: domain))
        appearance.saveMenuLanguage(.english)
        let session = WorkspaceSession(source: "原稿", appearanceStore: appearance)
        let window = makeWindow()
        defer { withExtendedLifetime(window) {} }
        session.window = window
        let original = try #require(session.tabs.selectedTab)
        session.noticeBlockedSystemDocumentOpen()
        let priorNotice = try #require(session.fileNotice)
        session.requestImagePreview()
        let request = try #require(session.imagePreviewRequest)
        #expect(request.language == .english)

        await session.openImagePreview(request.id, select: {
            appearance.saveMenuLanguage(.kana)
            return SelectedOpenAccess(url: url, needsStop: false)
        })

        #expect(session.imagePreviewNotice?.contains("image format") == true)
        #expect(session.fileNotice == priorNotice)
        #expect(session.imagePreviewRequest == nil && session.imagePreviewReport == nil)
        #expect(session.imagePreviewReadingID == nil && session.isBusy == false)
        #expect(session.tabs.selectedID == original.id && session.tabs.selectedTab?.document.revision == original.document.revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(original.document.source.utf8) == true)
        #expect(try Data(contentsOf: url) == bytes)
        session.requestImagePreview()
        let retry = try #require(session.imagePreviewRequest)
        #expect(retry.language == .kana && session.imagePreviewNotice == nil)
        session.dismissImagePreview(retry.id)
    }

    private final class SheetStateWindow: NSWindow {
        var simulatedSheet: NSWindow?
        override var attachedSheet: NSWindow? { simulatedSheet }
    }

    private func makeWindow() -> SheetStateWindow {
        SheetStateWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
                         backing: .buffered, defer: true)
    }

    private func installEditor(in window: NSWindow, source: String) throws -> NSTextView {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        editor.string = source
        window.contentView = editor
        try #require(window.makeFirstResponder(editor) && window.firstResponder === editor)
        return editor
    }

    private func makeTemporaryFolder() throws -> URL {
        // The production readers reject ancestor links, including the system /var alias.
        let canonicalPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let resolved = try #require(canonicalPath)
        defer { free(resolved) }
        let folder = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
            .appending(path: "hazakura-image-preview-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func removeTemporaryFolder(_ folder: URL) {
        let resolved = folder.resolvingSymlinksInPath()
        if resolved.path == folder.path { try? FileManager.default.removeItem(at: resolved) }
    }

    private func pngBytes() throws -> Data {
        // Synthetic static 3×2 RGBA PNG.
        try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAEUlEQVR4nGPYYhPVAMMMyBwAjSAKvXTpaNwAAAAASUVORK5CYII="
        ))
    }
}
