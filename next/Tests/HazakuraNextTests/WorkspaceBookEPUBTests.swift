import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspaceBookEPUBTests {
    @Test func writesTheConfirmedChaptersInExplicitOrderAndNeverReplacesAnExistingName() async throws {
        let session = WorkspaceSession(source: "# 最初の原稿")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let excluded = try #require(session.tabs.selectedID)
        session.applyCommittedSource("選択外の原稿", to: excluded)
        session.newTab()
        let last = try #require(session.tabs.selectedID)
        session.applyCommittedSource("# 最後の原稿", to: last)
        let drafts = session.tabs.recoveryDrafts
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "本.epub")

        let metadata = try MarkdownEPUBExport.Metadata(title: "Dawn & Dusk", author: "A. Writer", language: .english)
        let requestID = try stage(session, orderedTabIDs: [last, first])
        #expect(session.bookPreviewRequest == nil)
        #expect(session.epubMetadataRequestID == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.exportDestinationRequest(requestID) == nil)
        #expect(session.isBusy)
        #expect(session.confirmEPUBMetadata(requestID, metadata: .standard) == false)
        await session.writeRequestedExport(requestID, to: destination)
        #expect(FileManager.default.fileExists(atPath: destination.path) == false)
        #expect(session.exportRequest?.id == requestID)

        session.startBookExportMetadata(requestID)
        try #require(session.epubMetadataRequestID == requestID)
        #expect(session.exportPickerID == nil)
        #expect(session.exportDestinationRequest(requestID) == nil)
        let cover = try await EPUBCover.prepare(EPUBCoverTests.raster(width: 32, height: 48, type: .png))
        try #require(session.confirmEPUBMetadata(requestID, metadata: metadata, cover: cover))
        #expect(session.epubMetadataRequestID == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.exportDestinationRequest(requestID) == nil)
        session.startPickingEPUBExport(requestID)
        try #require(session.exportPickerID == requestID)
        await session.writeRequestedExport(requestID, to: destination)
        let data = try Data(contentsOf: destination)
        #expect(EPUBStoredArchive.hasMimetypePrefix(data))
        let stored = String(decoding: data, as: UTF8.self)
        #expect(stored.contains("<dc:title>Dawn &amp; Dusk</dc:title>"))
        #expect(stored.contains("<dc:creator>A. Writer</dc:creator>"))
        #expect(stored.contains("<dc:language>en</dc:language>"))
        #expect(stored.contains("xml:lang=\"en\" lang=\"en\""))
        #expect(stored.contains("properties=\"cover-image\""))
        #expect(data.range(of: cover.jpeg) != nil)
        let chapterOne = try #require(stored.range(of: "<title>原稿 1</title>"))
        let chapterTwo = try #require(stored.range(of: "<title>原稿 2</title>"))
        let opening = try #require(stored.range(of: "<h1>最後の原稿</h1>"))
        let ending = try #require(stored.range(of: "<h1>最初の原稿</h1>"))
        #expect(chapterOne.upperBound <= opening.lowerBound)
        #expect(opening.upperBound <= chapterTwo.lowerBound)
        #expect(chapterTwo.upperBound <= ending.lowerBound)
        #expect(stored.contains("選択外の原稿") == false)
        #expect(session.fileNotice?.contains("書き出しました") == true)

        let retry = try stage(session, orderedTabIDs: [first, last])
        try confirmAndPick(retry, in: session)
        await session.writeRequestedExport(retry, to: destination)
        #expect(session.fileNotice?.contains("既に") == true)
        #expect(try Data(contentsOf: destination) == data)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(session.tabs.selectedID == last)
        #expect(session.isBusy == false)
    }

    @Test func stagedAndCancelledOperationsCannotStartOrAuthorizeLaterWrites() async throws {
        let session = WorkspaceSession(source: "A")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        let stale = try stage(session, orderedTabIDs: [first, second])
        session.cancelExport(stale)
        let current = try stage(session, orderedTabIDs: [first, second])
        session.startBookExportMetadata(stale)
        #expect(session.epubMetadataRequestID == nil)
        #expect(session.exportPickerID == nil)
        session.cancelExport(stale)
        try confirmAndPick(current, in: session)
        session.startBookExportMetadata(current)
        #expect(session.epubMetadataRequestID == nil)
        #expect(session.exportPickerID == current)
        await session.writeRequestedExport(stale, to: URL(fileURLWithPath: "/synthetic/book.epub"), using: .init(
            writeEPUB: { _, _ in Issue.record("A stale permission cannot reach publication.") },
            renderBookEPUB: { _, _, _ in Issue.record("A stale request cannot start rendering."); return Data() }
        ))
        await session.writeRequestedExport(current, to: URL(fileURLWithPath: "/synthetic/book.pdf"), using: .init(
            writeEPUB: { _, _ in Issue.record("A mismatched extension cannot reach the writer.") },
            renderBookEPUB: { _, _, _ in Issue.record("A mismatched extension cannot start rendering."); return Data() }
        ))
        #expect(session.exportRequest == nil)
        #expect(session.fileNotice?.contains(".epub") == true)
    }

    @Test(arguments: [false, true])
    func changedNonactiveManuscriptOrCancellationDuringRenderPreventsPublishing(cancel: Bool) async throws {
        let session = WorkspaceSession(source: "A")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        let id = try stage(session, orderedTabIDs: [second, first])
        try confirmAndPick(id, in: session)
        let suspension = ExportSuspension()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await session.writeRequestedExport(id, to: URL(fileURLWithPath: "/synthetic/book.epub"), using: .init(
                    writeEPUB: { _, _ in Issue.record("An expired request cannot publish the archive.") },
                    renderBookEPUB: { sources, _, _ in
                        #expect(sources.map(\.id) == [second, first])
                        await suspension.pause()
                        return Data()
                    }
                ))
                suspension.resume()
            }
            await suspension.waitForPause()
            if cancel { session.cancelExport(id) }
            else { session.applyCommittedSource("変更された確定原文", to: first) }
            #expect(session.isBusy)
            suspension.resume()
        }
        #expect(session.exportRequest == nil)
        #expect(session.tabs.selectedID == second)
        if cancel { #expect(session.fileNotice == nil) }
        else { #expect(session.fileNotice?.contains("原稿の状態が変わった") == true) }
    }

    @Test func aLateCommitBeforeStagingDoesNotSwitchTheConfirmedInput() throws {
        let session = WorkspaceSession(source: "A")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.requestBookPreview()
        let book = try #require(session.bookPreviewRequest)
        let sources = session.confirmBookPreview(book.id, orderedTabIDs: [first, second])
        try #require(sources != nil)
        session.applyCommittedSource("新しい版", to: first)
        #expect(session.prepareBookEPUB(book.id) == false)
        #expect(session.exportRequest == nil)
        #expect(session.bookPreviewRequest?.id == book.id)
    }

    @Test(arguments: [false, true])
    func aChangedNonactiveManuscriptCannotAdvanceConfirmationOrPicker(afterConfirmation: Bool) throws {
        let session = WorkspaceSession(source: "A")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        let request = try stage(session, orderedTabIDs: [first, second])
        session.startBookExportMetadata(request)
        try #require(session.epubMetadataRequestID == request)
        if afterConfirmation {
            try #require(session.confirmEPUBMetadata(request, metadata: .standard))
        }
        session.applyCommittedSource("新しい版", to: first)
        let drafts = session.tabs.recoveryDrafts

        if afterConfirmation {
            session.startPickingEPUBExport(request)
        } else {
            #expect(session.confirmEPUBMetadata(request, metadata: .standard) == false)
        }
        #expect(session.exportRequest == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.fileNotice?.contains("原稿の状態が変わった") == true)
        #expect(session.tabs.selectedID == second)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    private func stage(_ session: WorkspaceSession, orderedTabIDs: [UUID], sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
        session.requestBookPreview()
        let book = try #require(session.bookPreviewRequest, sourceLocation: sourceLocation)
        let sources = session.confirmBookPreview(book.id, orderedTabIDs: orderedTabIDs)
        try #require(sources != nil, sourceLocation: sourceLocation)
        let prepared = session.prepareBookEPUB(book.id)
        try #require(prepared, sourceLocation: sourceLocation)
        return try #require(session.exportRequest?.id, sourceLocation: sourceLocation)
    }

    private func confirmAndPick(_ id: UUID, in session: WorkspaceSession, sourceLocation: SourceLocation = #_sourceLocation) throws {
        session.startBookExportMetadata(id)
        try #require(session.epubMetadataRequestID == id, sourceLocation: sourceLocation)
        try #require(session.confirmEPUBMetadata(id, metadata: .standard), sourceLocation: sourceLocation)
        session.startPickingEPUBExport(id)
        try #require(session.exportPickerID == id, sourceLocation: sourceLocation)
    }

    private func temporaryFolder() throws -> URL {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-book-epub-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }
}
