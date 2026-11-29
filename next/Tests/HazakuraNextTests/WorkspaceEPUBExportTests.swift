import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceEPUBExportTests {
    @Test func createsOnlyANewEPUBFromTheCommittedSelection() async throws {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-epub-workspace-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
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

        session.startPickingEPUBExport(first.id)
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
        session.startPickingEPUBExport(first.id)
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
        session.startPickingEPUBExport(stale)
        #expect(session.epubMetadataRequestID == current)
        #expect(session.exportPickerID == nil)
        #expect(session.fileNotice == nil)
        try #require(session.confirmEPUBMetadata(current, metadata: .standard))
        session.startPickingEPUBExport(stale)
        #expect(session.exportPickerID == nil)
        session.startPickingEPUBExport(current)
        try #require(session.exportPickerID == current)
        session.cancelEPUBMetadata(current)
        #expect(session.exportPickerID == current)
        session.cancelExport(current)
        #expect(session.exportRequest == nil)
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
            session.startPickingEPUBExport(request)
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

    private func requestAndPickEPUB(in session: WorkspaceSession, sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
        session.requestExport(.epub)
        let id = try #require(session.epubMetadataRequestID, sourceLocation: sourceLocation)
        try #require(session.confirmEPUBMetadata(id, metadata: .standard), sourceLocation: sourceLocation)
        session.startPickingEPUBExport(id)
        try #require(session.exportPickerID == id, sourceLocation: sourceLocation)
        return id
    }
}
