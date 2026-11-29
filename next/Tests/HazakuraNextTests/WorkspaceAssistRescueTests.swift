import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspaceAssistRescueTests {
    @Test func rescueSavesTheProtectedNativeBytesWithAnotherTabSelected() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.newTab()
        let siblingID = try #require(session.tabs.selectedID)
        try #require(siblingID != fixture.documentID)
        session.applyCommittedSource("別タブの原稿", to: siblingID)
        let drafts = session.tabs.recoveryDrafts
        let selection = fixture.editor.selectedRange()
        try #require(fixture.editor.window == nil)
        try #require(session.hasUnconfirmedAssistEdit)

        session.requestAssistRescueCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.documentID == fixture.documentID)
        #expect(request.encoding == .utf8BOM)
        try #require(session.prepareSaveCopyDestination(request.id))

        let writer = WriterProbe()
        await session.writeRequestedCopy(request.id, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls == [WriterProbe.Call(bytes: Data(fixture.nativeSource.utf8), encoding: .utf8BOM, url: destination)])
        #expect(session.saveCopyRequest == nil)
        #expect(session.fileNotice == "救出用のコピーを保存しました。元の原稿と復旧記録は変更していません。")
        #expect(session.hasUnconfirmedAssistEdit)
        #expect(session.tabs.selectedID == siblingID)
        #expect(session.tabs.recoveryDrafts == drafts)
        let protectedModel = try #require(session.tabs.tabs.first { $0.id == fixture.documentID }?.document)
        #expect(protectedModel.source.utf8.elementsEqual(fixture.modelSource.utf8))
        #expect(protectedModel.revision == fixture.modelRevision)
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))
        #expect(fixture.editor.selectedRange() == selection)
        #expect(session.selectedCopySaveStatus == nil)
        session.selectTab(fixture.documentID)
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(session.canSaveCopy == false)
        // Protection masks ordinary copy status, so check again after clearing the fixture state.
        session.finishAssistCommit(confirmed: true)
        #expect(session.selectedCopySaveStatus == nil)
    }

    @Test func rescueRoundTripsALeadingBodyBOMThroughTheDefaultWriter() async throws {
        let fixture = try ProtectedEdit()
        let source = "\u{FEFF}" + fixture.nativeSource
        fixture.editor.string = source
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        let canonical = try #require(FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation {
            $0.flatMap { Darwin.realpath($0, nil) }
        })
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let folder = root.appending(path: "hazakura-assist-rescue-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if folder.resolvingSymlinksInPath().path == folder.path {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let copy = folder.appending(path: "rescue.md")
        session.requestAssistRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(request))
        await session.writeRequestedCopy(request, to: copy)

        let expectedBytes = Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8)
        #expect(try Data(contentsOf: copy) == expectedBytes)
        let reopened = try await SelectedTextFile.read(from: copy)
        #expect(reopened.source.utf8.elementsEqual(source.utf8))
        #expect(session.hasUnconfirmedAssistEdit)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test(arguments: [RescueBlocker.adoptionInFlight, .modelComposition, .nativeComposition])
    func rescueDoesNotReserveUntilTheBlockingStateClears(_ blocker: RescueBlocker) throws {
        let fixture = try ProtectedEdit(finishAdoption: blocker != .adoptionInFlight)
        let session = fixture.session
        switch blocker {
        case .adoptionInFlight: break
        case .modelComposition:
            session.tabs.setComposing(true, in: fixture.documentID)
            try #require(session.tabs.isComposing)
        case .nativeComposition:
            fixture.editor.reportsMarkedText = true
            try #require(fixture.editor.hasMarkedText())
            try #require(session.tabs.isComposing == false)
        }

        session.requestAssistRescueCopy()
        #expect(session.saveCopyRequest == nil)
        #expect(session.hasUnconfirmedAssistEdit)

        switch blocker {
        case .adoptionInFlight: session.finishAssistCommit(confirmed: false)
        case .modelComposition: session.tabs.setComposing(false, in: fixture.documentID)
        case .nativeComposition: fixture.editor.reportsMarkedText = false
        }
        session.requestAssistRescueCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.documentID == fixture.documentID)
        session.cancelSaveCopy(request.id)
    }

    @Test func cancelledRescueCannotWriteOrConsumeALaterRequest() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.requestAssistRescueCopy()
        let cancelled = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(cancelled))
        session.cancelSaveCopy(cancelled)
        #expect(session.saveCopyRequest == nil)

        session.requestAssistRescueCopy()
        let retry = try #require(session.saveCopyRequest?.id)
        try #require(retry != cancelled)
        #expect(session.prepareSaveCopyDestination(cancelled) == false)
        let writer = WriterProbe()
        await session.writeRequestedCopy(cancelled, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls.isEmpty)
        #expect(session.saveCopyRequest?.id == retry)
        #expect(session.hasUnconfirmedAssistEdit)
        session.cancelSaveCopy(retry)
    }

    @Test(arguments: [false, true])
    func byteDifferentNativeTextInvalidatesRescue(_ changeAfterPreparation: Bool) async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        session.requestAssistRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        if changeAfterPreparation {
            try #require(session.prepareSaveCopyDestination(request))
        }
        // The display is equivalent, but the reserved document bytes are no longer the same.
        let changed = fixture.nativeSource.precomposedStringWithCanonicalMapping
        try #require(changed == fixture.nativeSource)
        try #require(changed.utf8.elementsEqual(fixture.nativeSource.utf8) == false)
        fixture.editor.string = changed
        try #require(fixture.editor.string.utf8.elementsEqual(changed.utf8))
        if !changeAfterPreparation {
            #expect(session.prepareSaveCopyDestination(request) == false)
        }
        let writer = WriterProbe()
        await session.writeRequestedCopy(request, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls.isEmpty)
        #expect(session.hasUnconfirmedAssistEdit)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(fixture.editor.string.utf8.elementsEqual(changed.utf8))
    }

    @Test func replacingProtectionInvalidatesRescueEvenWithIdenticalBytes() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.requestAssistRescueCopy()
        let request = try #require(session.saveCopyRequest)
        try #require(session.prepareSaveCopyDestination(request.id))

        // Simulate another adoption on the same tab and editor with the same resulting bytes.
        session.finishAssistCommit(confirmed: true)
        fixture.editor.string = fixture.modelSource
        try #require(session.beginAssistCommit(documentID: fixture.documentID, editor: fixture.editor,
                                               sourceBeforeEdit: fixture.modelSource))
        fixture.editor.string = fixture.nativeSource
        session.finishAssistCommit(confirmed: false)
        try #require(fixture.editor.string.utf8.elementsEqual(request.source.utf8))
        try #require(session.hasUnconfirmedAssistEdit)

        #expect(session.prepareSaveCopyDestination(request.id) == false)
        let writer = WriterProbe()
        await session.writeRequestedCopy(request.id, to: destination, using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls.isEmpty)
        #expect(session.hasUnconfirmedAssistEdit)
    }

    @Test(arguments: [false, true])
    func retainedEditorCompositionBlocksReservedRescue(_ startsAfterPreparation: Bool) async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.requestAssistRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        if startsAfterPreparation {
            try #require(session.prepareSaveCopyDestination(request))
        }

        fixture.editor.reportsMarkedText = true
        try #require(fixture.editor.hasMarkedText())
        try #require(session.tabs.isComposing == false && session.hasNativeMarkedText == false)
        if !startsAfterPreparation {
            #expect(session.prepareSaveCopyDestination(request) == false)
        }
        let writer = WriterProbe()
        await session.writeRequestedCopy(request, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls.isEmpty)
        #expect(fixture.editor.hasMarkedText())
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))
        #expect(session.hasUnconfirmedAssistEdit)
    }

    @Test func failedRescuePreservesProtectionAndAllowsExplicitRetry() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        session.requestAssistRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(request))
        let writer = WriterProbe()
        await session.writeRequestedCopy(request, to: destination) { source, encoding, url in
            await writer.record(source, encoding, url)
            throw SelectedTextCopyWriter.WriteError.alreadyExists
        }

        #expect(await writer.calls.count == 1)
        #expect(session.saveCopyRequest == nil)
        #expect(session.fileNotice != nil)
        #expect(session.hasUnconfirmedAssistEdit)
        #expect(session.prepareTabClose() == nil)
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(session.tabs.selectedTab?.document.revision == fixture.modelRevision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(fixture.modelSource.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))

        session.requestAssistRescueCopy()
        let retry = try #require(session.saveCopyRequest?.id)
        #expect(retry != request)
        session.cancelSaveCopy(retry)
    }

    enum RescueBlocker: Sendable {
        case adoptionInFlight, modelComposition, nativeComposition
    }

    private let destination = URL(fileURLWithPath: "/synthetic/rescue.md")

    // Inject the missed commit notification without a window, picker or actual IME session.
    @MainActor
    private struct ProtectedEdit {
        let session: WorkspaceSession
        let documentID: UUID
        let modelSource: String
        let nativeSource = "冒頭\r\nか\u{3099}🌸\r中段\n末尾"
        let modelRevision: UInt64
        let editor: NativeEditor

        init(finishAdoption: Bool = true) throws {
            let editor = NativeEditor(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            let modelSource = "採用前の原稿\r\n"
            let session = WorkspaceSession(source: "初稿")
            let documentID = try #require(session.tabs.selectedID)
            session.applyCommittedSource(modelSource, to: documentID)
            modelRevision = try #require(session.tabs.selectedTab?.document.revision)
            self.session = session
            self.documentID = documentID
            self.modelSource = modelSource
            self.editor = editor

            editor.string = modelSource
            try #require(session.beginAssistCommit(documentID: documentID, editor: editor, sourceBeforeEdit: modelSource))
            editor.string = nativeSource
            editor.setSelectedRange(NSRange(location: 0, length: 2))
            if finishAdoption { session.finishAssistCommit(confirmed: false) }
        }
    }

    @MainActor
    private final class NativeEditor: NSTextView {
        var reportsMarkedText = false

        override func hasMarkedText() -> Bool { reportsMarkedText }
    }

    private actor WriterProbe {
        struct Call: Equatable, Sendable {
            let bytes: Data
            let encoding: SelectedTextFile.Encoding
            let url: URL
        }

        private(set) var calls: [Call] = []

        func record(_ source: String, _ encoding: SelectedTextFile.Encoding, _ url: URL) {
            calls.append(.init(bytes: Data(source.utf8), encoding: encoding, url: url))
        }
    }
}
