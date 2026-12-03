import AppKit
import Darwin
@testable import HazakuraNext
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceCopySaveTests {
    @Test func explicitSaveFreezesOneSnapshotAndLeavesDraftOpen() async throws {
        let session = WorkspaceSession(source: "下書き")
        let draftID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("# か\u{3099}\r\n", to: draftID)
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(session.isBusy)
        #expect(!session.canEditSource)
        session.requestOpen()
        session.newTab()
        session.requestSaveCopy()
        #expect(session.openRequest == nil)
        #expect(session.tabs.tabs.count == 1)
        #expect(session.saveCopyRequest?.id == request.id)
        let intendedURL = URL(fileURLWithPath: "/synthetic/fixture.md")
        let writer = CopyWriterProbe()
        await session.writeRequestedCopy(request.id, to: intendedURL, using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls() == [CopyWriterProbe.Call(bytes: Data("# か\u{3099}\r\n".utf8), encoding: .utf8, url: intendedURL)])
        #expect(session.saveCopyRequest == nil)
        #expect(session.canEditSource)
        #expect(session.tabs.selectedID == draftID)
        #expect(session.tabs.recoveryDrafts.count == 1)
    }

    @Test(arguments: [WorkspaceMenuLanguage.english, .kana])
    func copyCollisionUsesTheSavedRequestLanguageAndKeepsBothVersions(_ language: WorkspaceMenuLanguage) async throws {
        let domain = "dev.hazakura.copy-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let folder = try makeCopyFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "existing.md")
        let existing = Data("既存\r\n".utf8)
        try existing.write(to: destination)
        let session = WorkspaceSession(source: "サンプル", appearanceStore: store)
        let documentID = try #require(session.tabs.selectedID)
        let edited = "新しい原稿👩‍💻\n"
        session.applyCommittedSource(edited, to: documentID)
        let recoveryBefore = session.tabs.recoveryDrafts
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.language == language)
        store.saveMenuLanguage(.japanese)

        await session.writeRequestedCopy(request.id, to: destination)

        let expected = language == .english
            ? "Could not save a copy. An item with that name already exists. Choose a different name."
            : "こぴーをほぞんできませんでした。おなじなまえのものがすでにあります。べつのなまえをえらんでください。"
        #expect(session.fileNotice == expected)
        #expect(try Data(contentsOf: destination) == existing)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(edited.utf8) == true)
        #expect(session.tabs.recoveryDrafts == recoveryBefore)
        #expect(session.selectedCopySaveStatus == nil)
        #expect(!session.isBusy)
        session.requestSaveCopy()
        #expect(session.saveCopyRequest?.language == .japanese)
    }

    @Test(arguments: [SelectedTextFile.Encoding.utf8, .utf8BOM, .utf16LE, .utf16BE, .legacyJapanese(.shiftJIS), .legacyJapanese(.eucJP)])
    func explicitCopyEncodingWritesExactBytesWithoutChangingTheDefault(_ encoding: SelectedTextFile.Encoding) async throws {
        let folder = try makeCopyFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "original.md")
        let destination = folder.appending(path: "copy.md")
        let initial = Data([0xEF, 0xBB, 0xBF]) + Data("開いた原文\n".utf8)
        try initial.write(to: original)
        let snapshot = try await SelectedTextFile.read(from: original)
        let session = WorkspaceSession(source: "原稿")
        session.tabs.openReadOnly(snapshot)
        session.requestSaveCopy(encoding: encoding)
        #expect(session.saveCopyRequest == nil)
        session.makeEditableCopy()
        let copy = try #require(session.tabs.selectedID)
        let source = "日\r\n#\r"
        session.applyCommittedSource(source, to: copy)
        let drafts = session.tabs.recoveryDrafts
        session.requestSaveCopy(encoding: encoding)
        let request = try #require(session.saveCopyRequest)
        #expect(request.encoding == encoding)
        session.requestSaveCopy(encoding: .utf8BOM)
        #expect(session.saveCopyRequest?.id == request.id)
        await session.writeRequestedCopy(request.id, to: destination)
        let expected: Data
        switch encoding {
        case .legacyJapanese(.shiftJIS): expected = Data([0x93, 0xFA, 0x0D, 0x0A, 0x23, 0x0D])
        case .legacyJapanese(.eucJP): expected = Data([0xC6, 0xFC, 0x0D, 0x0A, 0x23, 0x0D])
        default: expected = try markedBytes(source, encoding: encoding)
        }
        #expect(try Data(contentsOf: destination) == expected)
        #expect(try Data(contentsOf: original) == initial)
        #expect(session.tabs.selectedTab?.copyOrigin?.format.encoding == .utf8BOM)
        #expect(session.tabs.selectedID == copy && session.tabs.recoveryDrafts == drafts)
        #expect(session.selectedCopySaveStatus == .currentRevision)

        session.requestSaveCopy(encoding: encoding)
        let collision = try #require(session.saveCopyRequest?.id)
        await session.writeRequestedCopy(collision, to: original)
        #expect(session.fileNotice?.contains("既にあります") == true)
        #expect(try Data(contentsOf: original) == initial)
        #expect(session.tabs.recoveryDrafts == drafts && session.selectedCopySaveStatus == .currentRevision)
        session.requestSaveCopy()
        #expect(session.saveCopyRequest?.encoding == .utf8BOM)
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP], ["日🌸\r\n", "日\u{7F}\r\n"])
    func unrepresentableExplicitEncodingDoesNotCreateAFileOrLoseTheDraft(
        _ encoding: SelectedTextFile.LegacyJapaneseEncoding, _ source: String
    ) async throws {
        let folder = try makeCopyFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "copy.md")
        let session = WorkspaceSession(source: "原稿")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: id)
        let drafts = session.tabs.recoveryDrafts
        session.requestSaveCopy(encoding: .legacyJapanese(encoding))
        let request = try #require(session.saveCopyRequest)
        await session.writeRequestedCopy(request.id, to: destination)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let name = encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"
        #expect(session.fileNotice?.contains(name) == true)
        #expect(session.fileNotice?.contains("テキストとして扱えない") == true)
        #expect(session.tabs.selectedID == id && session.tabs.recoveryDrafts == drafts)
        #expect(session.selectedCopySaveStatus == nil && !session.isBusy)
        session.requestSaveCopy()
        #expect(session.saveCopyRequest?.encoding == .utf8)
    }

    @Test func savedCopyStatusFollowsTheExactRevisionInItsOwnTab() async throws {
        let session = WorkspaceSession(source: "下書き")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定原稿", to: id)
        let revision = session.tabs.selectedTab?.document.revision
        let recovery = session.tabs.recoveryDrafts
        #expect(session.selectedCopySaveStatus == nil)
        session.requestSaveCopy()
        let first = try #require(session.saveCopyRequest?.id)
        let destination = URL(fileURLWithPath: "/synthetic/copy.md")
        await session.writeRequestedCopy(first, to: destination) { _, _, _ in }
        #expect(session.selectedCopySaveStatus == .currentRevision)
        #expect(session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.recoveryDrafts == recovery)
        guard case .confirm = session.tabs.requestCloseSelected() else {
            Issue.record("Copy save must not bypass discard confirmation.")
            return
        }

        session.newTab()
        #expect(session.selectedCopySaveStatus == nil)
        session.tabs.select(id)
        #expect(session.selectedCopySaveStatus == .currentRevision)
        session.tabs.setComposing(true, in: id)
        #expect(session.selectedCopySaveStatus == nil)
        session.tabs.setComposing(false, in: id)
        #expect(session.selectedCopySaveStatus == .currentRevision)
        session.applyCommittedSource("新しい追記", to: id)
        session.applyCommittedSource("確定原稿", to: id)
        #expect(session.selectedCopySaveStatus == .earlierRevision)

        session.requestSaveCopy()
        let second = try #require(session.saveCopyRequest?.id)
        #expect(session.selectedCopySaveStatus == nil)
        session.cancelSaveCopy(second)
        #expect(session.selectedCopySaveStatus == .earlierRevision)
        session.requestSaveCopy()
        let failed = try #require(session.saveCopyRequest?.id)
        await session.writeRequestedCopy(failed, to: destination) { _, _, _ in
            throw SelectedTextCopyWriter.WriteError.alreadyExists
        }
        #expect(session.selectedCopySaveStatus == .earlierRevision)
        session.requestSaveCopy()
        let third = try #require(session.saveCopyRequest?.id)
        await session.writeRequestedCopy(third, to: destination) { _, _, _ in }
        #expect(session.selectedCopySaveStatus == .currentRevision)
    }

    @Test func aLateSuccessfulCopyRecordsOnlyWhatWasActuallyWritten() async throws {
        let session = WorkspaceSession(source: "初稿")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("書き出す版", to: id)
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest?.id)
        let finishWriting = AsyncStream<Void>.makeStream()
        defer { finishWriting.continuation.finish() }
        let destination = URL(fileURLWithPath: "/synthetic/older.md")
        let writer = CopyWriterProbe()
        let writing = Task.immediate { @MainActor in
            await session.writeRequestedCopy(request, to: destination) {
                await writer.record($0, $1, $2)
                for await _ in finishWriting.stream {}
            }
        }
        #expect(session.selectedCopySaveStatus == nil)
        session.applyCommittedSource("書き出し開始後の確定原稿", to: id)
        let recovery = session.tabs.recoveryDrafts
        finishWriting.continuation.finish()
        await writing.value
        #expect(await writer.calls() == [.init(bytes: Data("書き出す版".utf8), encoding: .utf8, url: destination)])
        #expect(session.selectedCopySaveStatus == .earlierRevision)
        #expect(session.tabs.recoveryDrafts == recovery)
    }

    @Test func cancelsOrRejectsAStaleRevisionWithoutWriting() async throws {
        let session = WorkspaceSession(source: "下書き")
        let draftID = try #require(session.tabs.selectedID)
        let destination = URL(fileURLWithPath: "/synthetic/never-written.md")
        let writer = CopyWriterProbe()
        session.tabs.setComposing(true, in: draftID)
        session.requestSaveCopy(encoding: .utf16BE)
        #expect(session.saveCopyRequest == nil)
        session.tabs.setComposing(false, in: draftID)
        session.requestSaveCopy(encoding: .utf16BE)
        let cancelled = try #require(session.saveCopyRequest?.id)
        session.cancelSaveCopy(cancelled)
        session.requestSaveCopy()
        let active = try #require(session.saveCopyRequest)
        #expect(active.encoding == .utf8)
        await session.writeRequestedCopy(cancelled, to: destination, using: { await writer.record($0, $1, $2) })
        #expect(session.saveCopyRequest?.id == active.id)
        session.cancelSaveCopy(active.id)
        session.requestSaveCopy(encoding: .utf8BOM)
        let stale = try #require(session.saveCopyRequest?.id)
        // Even a late native callback must not save under an older confirmation.
        session.applyCommittedSource("新しい原文", to: draftID)
        let drafts = session.tabs.recoveryDrafts
        await session.writeRequestedCopy(stale, to: destination, using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls().isEmpty)
        #expect(session.saveCopyRequest == nil)
        #expect(session.fileNotice != nil)
        #expect(session.tabs.selectedID == draftID && session.tabs.recoveryDrafts == drafts)
        #expect(session.tabs.selectedTab?.document.source == "新しい原文")
    }

    @Test func unconfirmedAssistBlocksCopySaveOnlyForTheAffectedTab() async throws {
        let fixture = try UnconfirmedAssistOutputFixture()
        let session = fixture.session
        session.newTab()
        let sibling = try #require(session.tabs.selectedID)
        let siblingSource = "別の原稿\r\n"
        session.applyCommittedSource(siblingSource, to: sibling)
        let drafts = session.tabs.recoveryDrafts
        session.selectTab(fixture.documentID)
        try #require(session.tabs.selectedID == fixture.documentID && session.canSaveCopy)
        try fixture.markUnconfirmed()

        #expect(session.canSaveCopy == false)
        session.requestSaveCopy(encoding: .utf16BE)
        #expect(session.saveCopyRequest == nil)
        // Keep checking the sibling even if a regression incorrectly reserved this request.
        if let rejectedID = session.saveCopyRequest?.id { session.cancelSaveCopy(rejectedID) }

        session.selectTab(sibling)
        try #require(session.tabs.selectedID == sibling)
        #expect(session.canSaveCopy)
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.documentID == sibling)
        let destination = URL(fileURLWithPath: "/synthetic/sibling.md")
        let writer = CopyWriterProbe()
        await session.writeRequestedCopy(request.id, to: destination, using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls() == [.init(bytes: Data(siblingSource.utf8), encoding: .utf8, url: destination)])
        #expect(session.selectedCopySaveStatus == .currentRevision)
        #expect(session.tabs.recoveryDrafts == drafts)
        fixture.expectProtectedEditUnchanged()
    }

    @Test func unconfirmedAssistBlocksReservedCopyDestinationAndWrite() async throws {
        let fixture = try UnconfirmedAssistOutputFixture()
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(request))
        try fixture.markUnconfirmed()

        #expect(session.prepareSaveCopyDestination(request) == false)
        let writer = CopyWriterProbe()
        // Simulate an already open picker returning a destination despite the new protection.
        await session.writeRequestedCopy(request, to: URL(fileURLWithPath: "/synthetic/copy.md"),
                                         using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls().isEmpty)
        #expect(session.saveCopyRequest == nil && session.isBusy == false)
        #expect(session.selectedCopySaveStatus == nil)
        #expect(session.fileNotice != nil)
        #expect(session.tabs.selectedID == fixture.documentID && session.tabs.recoveryDrafts == drafts)
        fixture.expectProtectedEditUnchanged()
    }

    @Test func nativeCompositionBlocksNewCopySaveAndHidesItsStatusBeforeModelNotification() async throws {
        let (session, window, view) = try nativeSaveFixture()
        defer { window.close() }
        session.requestSaveCopy()
        let saved = try #require(session.saveCopyRequest?.id)
        await session.writeRequestedCopy(saved, to: URL(fileURLWithPath: "/synthetic/copy.md")) { _, _, _ in }
        try #require(session.selectedCopySaveStatus == .currentRevision)

        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        #expect(!session.canSaveCopy)
        #expect(session.selectedCopySaveStatus == nil)
        session.requestSaveCopy()
        #expect(session.saveCopyRequest == nil)
        #expect(view.hasMarkedText())
    }

    @Test func compositionBeforeTheSaveTaskPreventsPresentingTheDestinationPicker() throws {
        let (session, window, view) = try nativeSaveFixture()
        defer { window.close() }
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest?.id)
        #expect(session.prepareSaveCopyDestination(request))
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)

        #expect(!session.prepareSaveCopyDestination(request))
        session.cancelSaveCopy(request) // The view's picker task does this on exit.
        #expect(!session.isBusy)
        #expect(session.fileNotice != nil)
        #expect(view.hasMarkedText())
        #expect(window.firstResponder === view)
    }

    @Test func nativeCompositionAfterChoosingADestinationPreventsWritingUntilARetry() async throws {
        let (session, window, view) = try nativeSaveFixture()
        defer { window.close() }
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定原稿\r\n", to: id)
        let drafts = session.tabs.recoveryDrafts
        let destination = URL(fileURLWithPath: "/synthetic/copy.md")
        let writer = CopyWriterProbe()
        session.requestSaveCopy(encoding: .utf16LE)
        let request = try #require(session.saveCopyRequest?.id)
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        let selection = view.selectedRange()
        let marked = view.markedRange()

        await session.writeRequestedCopy(request, to: destination, using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls().isEmpty)
        #expect(session.saveCopyRequest == nil)
        #expect(session.selectedCopySaveStatus == nil)
        #expect(session.fileNotice != nil)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(view.hasMarkedText())
        #expect(view.selectedRange() == selection && view.markedRange() == marked)
        #expect(window.firstResponder === view)

        view.unmarkText()
        session.requestSaveCopy()
        let retry = try #require(session.saveCopyRequest?.id)
        await session.writeRequestedCopy(retry, to: destination, using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls() == [.init(bytes: Data("確定原稿\r\n".utf8), encoding: .utf8, url: destination)])
        #expect(session.selectedCopySaveStatus == .currentRevision)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    private func nativeSaveFixture() throws -> (WorkspaceSession, NSWindow, NSTextView) {
        let delegate = ScratchApplicationDelegate(source: "下書き")
        let window = delegate.prepareWindow()
        let session = try #require(delegate.session)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        return (session, window, view)
    }

    private func markText(in view: NSTextView) {
        view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func writingPreventsQuitAndDuplicateWritesUntilItFinishes() async throws {
        let delegate = ScratchApplicationDelegate(source: "下書き")
        let window = delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(delegate.session)
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest?.id)
        let destination = URL(fileURLWithPath: "/synthetic/final.md")
        let began = AsyncStream<Void>.makeStream()
        let unblock = AsyncStream<Void>.makeStream()
        defer { began.continuation.finish(); unblock.continuation.finish() }
        let probe = CopyWriterProbe()
        // Reserve the injected writer before the hidden window's SwiftUI picker task gets a turn.
        let writing = Task.immediate { @MainActor in
            await session.writeRequestedCopy(request, to: destination) { source, encoding, url in
                await probe.record(source, encoding, url)
                began.continuation.finish()
                for await _ in unblock.stream {}
            }
        }
        for await _ in began.stream {}
        #expect(!delegate.windowShouldClose(window))
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateCancel)
        session.cancelSaveCopy(request)
        await session.writeRequestedCopy(request, to: destination, using: { await probe.record($0, $1, $2) })
        #expect(await probe.calls().count == 1)
        #expect(session.saveCopyRequest?.id == request)
        unblock.continuation.finish()
        await writing.value
        #expect(!session.isBusy)
    }

    @Test(arguments: [SelectedTextFile.Encoding.utf16LE, .utf16BE])
    func nativeAppendPreservesUTF16ByteOrderAndMixedLineEndings(_ encoding: SelectedTextFile.Encoding) async throws {
        let folder = try makeCopyFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "original.txt")
        let destination = folder.appending(path: "copy.txt")
        let text = "春\r\n夏\n秋\r冬"
        let originalBytes = try markedBytes(text, encoding: encoding)
        let expected = originalBytes + Data(encoding == .utf16LE ? [0x21, 0] : [0, 0x21])
        try originalBytes.write(to: original)

        let snapshot = try await SelectedTextFile.read(from: original)
        let session = WorkspaceSession(source: "合成原稿")
        let opened = session.tabs.openReadOnly(snapshot)
        let originalID = try #require(opened)
        session.makeEditableCopy()
        let copy = try #require(session.tabs.selectedTab)
        try #require(copy.id != originalID && !copy.isReadOnly)
        let id = copy.id
        let coordinator = TextKitEditor(initialText: copy.document.source, documentID: id,
                                        canEdit: { session.canEditSource },
                                        onCompositionChange: { session.tabs.setComposing($0, in: id) }) { source in
            session.applyCommittedSource(source, to: id)
        }.makeCoordinator()
        let scroll = TextKitEditor.makeScrollView(initialText: copy.document.source, documentID: id,
                                                 coordinator: coordinator)
        let view = try #require(scroll.documentView as? NSTextView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close(); withExtendedLifetime(coordinator) {} }
        window.contentView = scroll
        session.window = window
        try #require(window.firstResponder === view)
        try #require(view.string.utf8.elementsEqual(text.utf8))

        view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        view.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        let edited = text + "!"
        #expect(view.string.utf8.elementsEqual(edited.utf8))
        let committed = try #require(session.tabs.selectedTab)
        #expect(committed.document.source.utf8.elementsEqual(edited.utf8))
        #expect(committed.document.revision > copy.document.revision)
        let draft = try #require(session.tabs.recoveryDraft(for: id))

        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.encoding == encoding)
        await session.writeRequestedCopy(request.id, to: destination)
        #expect(session.selectedCopySaveStatus == .currentRevision)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(try Data(contentsOf: destination) == expected)
        #expect(try Data(contentsOf: original) == originalBytes)
    }

    @Test(arguments: [SelectedTextFile.Encoding.utf8BOM, .utf16LE, .utf16BE])
    func createsASeparateExactBOMCopyEvenIfTheOpenedFileChanges(_ encoding: SelectedTextFile.Encoding) async throws {
        let folder = try makeCopyFixtureFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "original.md")
        let destination = folder.appending(path: "copy.md")
        let initial = try markedBytes("# 最初の原文\r\n", encoding: encoding)
        try initial.write(to: original)
        let snapshot = try await SelectedTextFile.read(from: original)
        let session = WorkspaceSession(source: "サンプル")
        let opened = session.tabs.openReadOnly(snapshot)
        let originalTab = try #require(opened)
        session.requestSaveCopy()
        #expect(session.saveCopyRequest == nil)
        session.makeEditableCopy()
        let copy = try #require(session.tabs.selectedID)
        #expect(copy != originalTab)
        let edited = "# か\u{3099}\r\n末尾\r"
        session.applyCommittedSource(edited, to: copy)
        let external = Data("外部の更新".utf8)
        try external.write(to: original, options: .atomic)
        session.requestSaveCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.encoding == encoding)
        await session.writeRequestedCopy(request.id, to: destination)
        #expect(try Data(contentsOf: original) == external)
        #expect(try Data(contentsOf: destination) == markedBytes(edited, encoding: encoding))
        #expect(session.selectedCopySaveStatus == .currentRevision)
        #expect(session.tabs.tabs.first(where: { $0.id == originalTab })?.selectedFile?.originalBytes == initial)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(edited.utf8) == true)

        let draft = try #require(session.tabs.recoveryDraft(for: copy))
        let recovered = session.tabs.restoreDraft(draft)
        try #require(recovered != nil)
        session.requestSaveCopy()
        let recoveredRequest = try #require(session.saveCopyRequest)
        #expect(recoveredRequest.encoding == .utf8)
        #expect(recoveredRequest.source.utf8.elementsEqual(edited.utf8))
    }

    private func makeCopyFixtureFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(root)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-copy-workspace-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func markedBytes(_ source: String, encoding: SelectedTextFile.Encoding) throws -> Data {
        switch encoding {
        case .utf8: Data(source.utf8)
        case .utf8BOM: Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8)
        case .utf16LE: Data([0xFF, 0xFE]) + (try #require(source.data(using: .utf16LittleEndian)))
        case .utf16BE: Data([0xFE, 0xFF]) + (try #require(source.data(using: .utf16BigEndian)))
        case .legacyJapanese: throw FixtureError.expectedUnicode
        }
    }

    private enum FixtureError: Error {
        case expectedUnicode
    }

    @Test(arguments: [SelectedTextCopyWriter.WriteError.alreadyExists, .ambiguousLeadingBOM])
    func writerFailureDoesNotReplaceOrClearTheDraft(_ failure: SelectedTextCopyWriter.WriteError) async throws {
        let session = WorkspaceSession(source: "下書き")
        let id = try #require(session.tabs.selectedID)
        let edited = failure == .ambiguousLeadingBOM ? "\u{FEFF}手元の編集" : "手元の編集"
        session.applyCommittedSource(edited, to: id)
        let before = session.tabs.recoveryDrafts
        session.exitNotice = "古い終了エラー"
        session.requestSaveCopy()
        #expect(session.exitNotice == nil)
        let request = try #require(session.saveCopyRequest?.id)
        await session.writeRequestedCopy(request, to: URL(fileURLWithPath: "/synthetic/copy.md")) { _, _, _ in
            throw failure
        }
        #expect(session.saveCopyRequest == nil)
        #expect(session.selectedCopySaveStatus == nil)
        let expectedNotice = failure == .ambiguousLeadingBOM ? "U+FEFF" : "既に"
        #expect(session.fileNotice?.contains(expectedNotice) == true)
        #expect(session.tabs.recoveryDrafts == before)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(edited.utf8) == true)
        session.requestOpen()
        #expect(session.fileNotice == nil)
        let openID = try #require(session.openRequest)
        await session.openSelectedFile(openID) { _ in throw SelectedTextFile.ReadError.tooLarge }
        await session.openSelectedFile(UUID()) { _ in
            Issue.record("An obsolete open must not start a read.")
            throw SelectedTextFile.ReadError.notRegularFile
        }
        #expect(session.openRequest == nil)
        #expect(session.fileNotice == "開けませんでした。10 MiB以下のテキストを選んでください。")

        session.requestOpen()
        let cancelled = try #require(session.openRequest)
        let selected = session.tabs.selectedID
        await session.openSelectedFile(cancelled) { _ in
            session.cancelOpen(cancelled)
            #expect(session.isBusy)
            session.requestOpen()
            session.newTab()
            #expect(session.openRequest == nil)
            #expect(session.tabs.selectedID == selected)
            throw SelectedTextFile.ReadError.notRegularFile
        }
        #expect(!session.isBusy)
        #expect(session.fileNotice == nil)
        session.requestOpen()
        let current = try #require(session.openRequest)
        #expect(current != cancelled)
        session.cancelOpen(current)
    }
}

/// Simulate a native edit whose commit callback did not update the model, with no window or picker.
@MainActor
struct UnconfirmedAssistOutputFixture {
    let session: WorkspaceSession
    let documentID: UUID
    let committed: String
    private let candidate = "# 編集面にだけある本文"
    private let editor: NSTextView
    private let revision: UInt64

    init() throws {
        let session = WorkspaceSession(source: "初稿")
        let documentID = try #require(session.tabs.selectedID)
        let committed = "# か\u{3099}\r\n確定原稿"
        session.applyCommittedSource(committed, to: documentID)
        let editor = NSTextView()
        editor.string = committed
        self.session = session
        self.documentID = documentID
        self.committed = committed
        self.editor = editor
        revision = try #require(session.tabs.selectedTab?.document.revision)
    }

    func markUnconfirmed(sourceLocation: SourceLocation = #_sourceLocation) throws {
        try #require(session.beginAssistCommit(documentID: documentID, editor: editor, sourceBeforeEdit: committed),
                     sourceLocation: sourceLocation)
        editor.string = candidate
        session.finishAssistCommit(confirmed: false)
        try #require(session.hasUnconfirmedAssistEdit, sourceLocation: sourceLocation)
    }

    func expectProtectedEditUnchanged(sourceLocation: SourceLocation = #_sourceLocation) {
        let document = session.tabs.tabs.first { $0.id == documentID }?.document
        #expect(document?.source.utf8.elementsEqual(committed.utf8) == true, sourceLocation: sourceLocation)
        #expect(document?.revision == revision, sourceLocation: sourceLocation)
        #expect(editor.string.utf8.elementsEqual(candidate.utf8), sourceLocation: sourceLocation)
        #expect(session.hasUnconfirmedAssistEdit, sourceLocation: sourceLocation)
    }
}

private actor CopyWriterProbe {
    struct Call: Equatable {
        let bytes: Data
        let encoding: SelectedTextFile.Encoding
        let url: URL
    }

    private var history: [Call] = []

    func record(_ source: String, _ encoding: SelectedTextFile.Encoding, _ url: URL) {
        history.append(Call(bytes: Data(source.utf8), encoding: encoding, url: url))
    }

    func calls() -> [Call] { history }
}
