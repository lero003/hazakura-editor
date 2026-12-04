import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceEPUBExportTests {
    @Test func createsOnlyANewEPUBFromTheCommittedSelection() async throws {
        let folder = try temporaryExportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "原稿.EPUB")
        let original = folder.appending(path: "原本.md")
        let committed = "# 一章\r\n\r\n## 二章\r\n\r\n末尾の本文"
        try Data(committed.utf8).write(to: original)
        let selected = try await SelectedTextFile.read(from: original)
        let session = WorkspaceSession(source: "# 選択していない原稿")
        let opened = session.tabs.openReadOnly(selected)
        let documentID = try #require(opened)
        let revision = try #require(session.tabs.selectedTab?.document.revision)

        let metadata = try MarkdownEPUBExport.Metadata(title: "桜 & 月", author: "花子 <編集者>", language: .japanese)
        session.requestExport(.epub)
        let first = try #require(session.exportRequest)
        let coverURL = folder.appending(path: "元の表紙.png")
        let png = try EPUBCoverTests.raster(width: 32, height: 48, type: .png)
        try png.write(to: coverURL)
        let cover = try await EPUBCover.read(from: coverURL)
        #expect(session.epubMetadataRequestID == first.id)
        #expect(session.exportPickerID == nil)
        #expect(session.exportDestinationRequest(first.id) == nil)
        session.requestExport(.pdf)
        #expect(session.exportRequest?.id == first.id)
        #expect(session.exportRequest?.format == .epub)

        session.startPickingExportDestination(first.id)
        #expect(session.epubMetadataRequestID == first.id)
        await session.writeRequestedExport(first.id, to: destination)
        #expect(FileManager.default.fileExists(atPath: destination.path) == false)
        try #require(session.confirmEPUBMetadata(first.id, metadata: metadata, cover: cover))
        #expect(session.epubMetadataRequestID == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.exportDestinationRequest(first.id) == nil)
        #expect(session.confirmEPUBMetadata(first.id, metadata: .standard) == false)
        session.cancelEPUBMetadata(first.id) // A sheet's delayed dismissal cannot cancel a confirmed request.
        await session.writeRequestedExport(first.id, to: destination)
        #expect(FileManager.default.fileExists(atPath: destination.path) == false)
        session.startPickingExportDestination(first.id)
        try #require(session.exportPickerID == first.id)
        await session.writeRequestedExport(first.id, to: destination)

        let bytes = try Data(contentsOf: destination)
        #expect(EPUBStoredArchive.hasMimetypePrefix(bytes))
        let stored = String(decoding: bytes, as: UTF8.self)
        #expect(stored.contains("<dc:title>桜 &amp; 月</dc:title>"))
        #expect(stored.contains("<dc:creator>花子 &lt;編集者&gt;</dc:creator>"))
        #expect(stored.contains("<dc:language>ja</dc:language>"))
        #expect(stored.contains("xml:lang=\"ja\" lang=\"ja\""))
        #expect(stored.contains("末尾の本文"))
        #expect(stored.contains("properties=\"cover-image\""))
        #expect(!stored.contains("元の表紙.png"))
        #expect(bytes.range(of: cover.jpeg) != nil)
        #expect(try Data(contentsOf: coverURL) == png)
        #expect(stored.contains("選択していない原稿") == false)
        #expect(session.fileNotice?.contains("EPUBを書き出しました") == true)

        let retry = try requestAndPickEPUB(in: session)
        await session.writeRequestedExport(retry, to: destination)
        #expect(session.fileNotice?.contains("既に") == true)
        #expect(try Data(contentsOf: destination) == bytes)
        let withoutCover = folder.appending(path: "表紙なし.epub")
        let restarted = try requestAndPickEPUB(in: session)
        await session.writeRequestedExport(restarted, to: withoutCover)
        let restartedBytes = try Data(contentsOf: withoutCover)
        #expect(restartedBytes.range(of: Data("cover.jpg".utf8)) == nil)
        #expect(restartedBytes.range(of: cover.jpeg) == nil)
        #expect(try Data(contentsOf: original) == Data(committed.utf8))
        #expect(session.tabs.selectedID == documentID)
        #expect(session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.recoveryDrafts.isEmpty)
        #expect(session.canExport)
    }

    @Test(arguments: [200 * 1_024, 1_024 * 1_024 + 1])
    func longSingleManuscriptExportPreservesTheDraft(_ sourceBytes: Int) async throws {
        let heading = "# 合成の長い原稿\r\n\r\n"
        let paragraph = String(repeating: "春の庭に光が差し、風に揺れる桜を眺めました。", count: 4)
        let block = paragraph + "\r\n\r\n"
        let closing = "\r\n\r\n## 末章\r\n\r\n桜 & 末尾の目印。\r\n"
        let (repetitions, remainder) = (sourceBytes - heading.utf8.count - closing.utf8.count)
            .quotientAndRemainder(dividingBy: block.utf8.count)
        let source = heading + String(repeating: block, count: repetitions) + String(repeating: "x", count: remainder) + closing
        try #require(source.utf8.count == sourceBytes)

        let folder = try temporaryExportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "原本.md")
        let destination = folder.appending(path: "書き出し.epub")
        let recoveryDirectory = folder.appending(path: "recovery", directoryHint: .isDirectory)
        let savedBytes = Data("\u{FEFF}# 保存版だけの見出し\r\n".utf8)
        try savedBytes.write(to: original, options: .withoutOverwriting)
        try #require(FileManager.default.fileExists(atPath: destination.path) == false)

        let store = DraftRecoveryStore(directory: recoveryDirectory)
        let recovery = RecoveryCheckpointQueue(store: store)
        let session = WorkspaceSession(source: "# 別のタブの見出し", recovery: recovery)
        session.requestOpenForEditing()
        let open = try #require(session.openRequest)
        await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(url: original, needsStop: false) }
        let opened = try #require(session.tabs.selectedTab)
        let baseline = try #require(opened.originalSaveBaseline)
        try #require(baseline.originalBytes == savedBytes)
        let tabIDs = session.tabs.tabs.map(\.id)
        session.applyCommittedSource(source, to: opened.id)
        let draft = try #require(session.tabs.recoveryDraft(for: opened.id))
        await recovery.waitForCurrentWorker()
        try #require(recovery.hasCheckpointed(draft))

        session.requestExport(.epub)
        let request: UUID?
        if sourceBytes > 1_024 * 1_024 {
            #expect(session.exportRequest == nil)
            #expect(session.epubMetadataRequestID == nil)
            #expect(session.exportPickerID == nil)
            #expect(session.completedExport == nil)
            #expect(session.fileNotice?.contains("EPUBを書き出せませんでした") == true)
            #expect(session.fileNotice?.contains("1024 KiB") == true)
            request = nil
        } else {
            let metadata = try MarkdownEPUBExport.Metadata(title: "桜 & 校正", author: "合成著者", language: .japanese)
            let metadataRequest = try #require(session.epubMetadataRequestID)
            try #require(session.confirmEPUBMetadata(metadataRequest, metadata: metadata))
            session.startPickingExportDestination(metadataRequest)
            try #require(session.exportDestinationRequest(metadataRequest) != nil)
            await session.writeRequestedExport(metadataRequest, to: destination)
            request = metadataRequest
        }

        #expect(session.exportRequest == nil && session.isBusy == false && session.canEditSource)
        #expect(session.tabs.selectedID == opened.id && session.tabs.tabs.map(\.id) == tabIDs)
        let after = try #require(session.tabs.selectedTab)
        #expect(after.document.source.utf8.elementsEqual(source.utf8))
        #expect(after.document.revision == draft.revision && after.isDirty)
        #expect(after.originalSaveBaseline?.version == baseline.version)
        #expect(after.originalSaveBaseline?.originalBytes == savedBytes)
        #expect(try Data(contentsOf: original) == savedBytes)
        #expect(session.tabs.recoveryDrafts == [draft])
        await recovery.waitForCurrentWorker()
        #expect(try await store.drafts() == [draft])

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        let originalEntries = Set([original.lastPathComponent, recoveryDirectory.lastPathComponent])
        if let request {
            #expect(session.completedExport?.id == request)
            #expect(files == originalEntries.union([destination.lastPathComponent]))
            let archive = try Data(contentsOf: destination)
            #expect(EPUBStoredArchive.hasMimetypePrefix(archive))
            #expect(archive.range(of: Data("<dc:title>桜 &amp; 校正</dc:title>".utf8)) != nil)
            #expect(archive.range(of: Data("<dc:creator>合成著者</dc:creator>".utf8)) != nil)
            #expect(archive.range(of: Data("<dc:language>ja</dc:language>".utf8)) != nil)
            let contents = String(decoding: archive, as: UTF8.self)
            #expect(contents.components(separatedBy: "<p>\(paragraph)</p>").count - 1 == repetitions)
            #expect(contents.contains("<h2>末章</h2>"))
            #expect(contents.contains("<p>桜 &amp; 末尾の目印。</p>"))
        } else {
            #expect(files == originalEntries)
        }
    }

    @Test func aCancelledMetadataRequestCannotAdvanceOrDismissANewerRequest() async throws {
        let cover = try await EPUBCover.prepare(EPUBCoverTests.raster(width: 32, height: 48, type: .png))
        let session = WorkspaceSession(source: "# 原稿")
        session.requestExport(.epub)
        let stale = try #require(session.epubMetadataRequestID)
        session.cancelEPUBMetadata(stale)
        #expect(session.exportRequest == nil)
        #expect(session.isBusy == false)
        #expect(session.fileNotice == nil)
        #expect(session.confirmEPUBMetadata(stale, metadata: .standard) == false)

        session.requestExport(.epub)
        let current = try #require(session.epubMetadataRequestID)
        #expect(current != stale)
        #expect(session.confirmEPUBMetadata(stale, metadata: .standard, cover: cover) == false)
        session.cancelEPUBMetadata(stale)
        session.startPickingExportDestination(stale)
        #expect(session.epubMetadataRequestID == current)
        #expect(session.exportPickerID == nil)
        #expect(session.fileNotice == nil)
        try #require(session.confirmEPUBMetadata(current, metadata: .standard))
        session.startPickingExportDestination(stale)
        #expect(session.exportPickerID == nil)
        session.startPickingExportDestination(current)
        try #require(session.exportPickerID == current)
        session.dismissEPUBMetadata(current)
        #expect(session.exportPickerID == current)
        session.cancelExport(current)
        #expect(session.exportRequest == nil)
    }

    enum MetadataAction: CaseIterable, Sendable { case cancel, confirm }

    @Test(arguments: MetadataAction.allCases)
    func metadataActionWaitsForTheSheetFieldToFinishComposition(_ action: MetadataAction) throws {
        _ = NSApplication.shared
        let source = "# 編集中の原稿\r\n\r\n末尾 🌸"
        let session = WorkspaceSession(source: "初稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let revision = try #require(session.tabs.selectedTab?.document.revision)
        let drafts = session.tabs.recoveryDrafts

        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let host = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { host.simulatedSheet = nil; sheet.close(); host.close() }
        session.window = host
        session.requestExport(.epub)
        let id = try #require(session.epubMetadataRequestID)
        let metadata = try MarkdownEPUBExport.Metadata(title: "書名", author: "著者", language: .japanese)

        // Exercise the session boundary with AppKit's marked-text state, not OS key delivery.
        let fieldEditor = NSTextView(frame: frame)
        fieldEditor.isFieldEditor = true
        sheet.contentView = fieldEditor
        try #require(sheet.makeFirstResponder(fieldEditor) && sheet.firstResponder === fieldEditor)
        host.simulatedSheet = sheet
        fieldEditor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(fieldEditor.hasMarkedText() && session.hasNativeMarkedText == false && session.tabs.isComposing == false)
        let marked = fieldEditor.markedRange()
        let selection = fieldEditor.selectedRange()

        switch action {
        case .cancel:
            session.cancelEPUBMetadata(id)
        case .confirm:
            try #require(session.confirmEPUBMetadata(id, metadata: metadata) == false)
        }
        try #require(session.epubMetadataRequestID == id)
        #expect(session.exportRequest?.waitsForDestination == false)
        #expect(session.exportPickerID == nil && session.completedExport == nil)
        #expect(session.fileNotice == nil)
        #expect(sheet.firstResponder === fieldEditor && fieldEditor.hasMarkedText())
        #expect(fieldEditor.markedRange() == marked && fieldEditor.selectedRange() == selection)
        #expect(fieldEditor.string == "候補")

        fieldEditor.unmarkText()
        try #require(fieldEditor.hasMarkedText() == false)
        switch action {
        case .cancel:
            session.cancelEPUBMetadata(id)
            #expect(session.exportRequest == nil)
        case .confirm:
            try #require(session.confirmEPUBMetadata(id, metadata: metadata))
            #expect(session.exportRequest?.id == id && session.exportRequest?.waitsForDestination == true)
        }
        #expect(session.epubMetadataRequestID == nil && session.exportPickerID == nil)
        #expect(session.tabs.selectedID == documentID && session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    private final class SheetStateWindow: NSWindow {
        var simulatedSheet: NSWindow?
        override var attachedSheet: NSWindow? { simulatedSheet ?? super.attachedSheet }
    }

    enum SourceChange: CaseIterable, Sendable { case revision, modelComposition }

    @Test(arguments: SourceChange.allCases, [false, true])
    func changedSourceCannotAdvanceConfirmationOrPicker(_ change: SourceChange, afterConfirmation: Bool) throws {
        let original = "# 原稿"
        let session = WorkspaceSession(source: original)
        let documentID = try #require(session.tabs.selectedID)
        session.requestExport(.epub)
        let request = try #require(session.epubMetadataRequestID)
        if afterConfirmation {
            try #require(session.confirmEPUBMetadata(request, metadata: .standard))
        }
        switch change {
        case .revision:
            session.applyCommittedSource("# 編集", to: documentID)
            session.applyCommittedSource(original, to: documentID)
        case .modelComposition:
            session.tabs.setComposing(true, in: documentID)
            try #require(session.tabs.isComposing)
        }
        let drafts = session.tabs.recoveryDrafts

        if afterConfirmation {
            session.startPickingExportDestination(request)
        } else {
            #expect(session.confirmEPUBMetadata(request, metadata: .standard) == false)
        }
        #expect(session.exportRequest == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.tabs.selectedID == documentID)
        #expect(session.tabs.selectedTab?.document.source == original)
        #expect(session.tabs.recoveryDrafts == drafts)
        switch change {
        case .revision:
            #expect(session.fileNotice?.contains("原稿の状態が変わった") == true)
        case .modelComposition:
            #expect(session.tabs.isComposing)
            #expect(session.fileNotice?.contains("変換") == true)
        }
    }

    @Test func aPDFPathIsRejectedBeforeGeneratingEPUB() async throws {
        let session = WorkspaceSession(source: "# 原稿")
        let id = try requestAndPickEPUB(in: session)
        let destination = URL(fileURLWithPath: "/synthetic/export.pdf")
        await session.writeRequestedExport(id, to: destination, using: .init(renderEPUB: { _, _, _ in
            Issue.record("A mismatched extension cannot start EPUB generation.")
            throw CancellationError()
        }, writeEPUB: { _, _ in Issue.record("A mismatched extension cannot reach the writer.") }))
        #expect(session.fileNotice?.contains(".epub") == true)
        #expect(session.exportRequest == nil)
    }

    @Test func aLateArchiveCannotWriteAfterTheDraftChanges() async throws {
        let session = WorkspaceSession(source: "# 原稿")
        let documentID = try #require(session.tabs.selectedID)
        let request = try requestAndPickEPUB(in: session)
        let destination = URL(fileURLWithPath: "/synthetic/export.epub")
        let suspension = ExportSuspension()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await session.writeRequestedExport(request, to: destination, using: .init(renderEPUB: { _, _, _ in
                    await suspension.pause()
                    return Data()
                }, writeEPUB: { _, _ in Issue.record("An obsolete EPUB must not reach the writer.") }))
                suspension.resume()
            }
            await suspension.waitForPause()
            session.applyCommittedSource("# 新しい原稿", to: documentID)
            suspension.resume()
        }

        #expect(session.exportRequest == nil)
        #expect(session.fileNotice?.contains("原稿の状態が変わったため、EPUBを書き出していません") == true)
        #expect(session.tabs.selectedTab?.document.source == "# 新しい原稿")
    }

    private func temporaryExportFolder() throws -> URL {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-epub-workspace-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func requestAndPickEPUB(in session: WorkspaceSession, sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
        session.requestExport(.epub)
        let id = try #require(session.epubMetadataRequestID, sourceLocation: sourceLocation)
        try #require(session.confirmEPUBMetadata(id, metadata: .standard), sourceLocation: sourceLocation)
        session.startPickingExportDestination(id)
        try #require(session.exportPickerID == id, sourceLocation: sourceLocation)
        return id
    }
}
