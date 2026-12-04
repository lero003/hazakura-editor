import AppKit
import Darwin
@testable import HazakuraNext
import Foundation
import HazakuraNextCore
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceHTMLExportTests {
    private let destination = URL(fileURLWithPath: "/synthetic/export.html")

    @Test func exportsOnlyTheSelectedCommittedSnapshotWithoutChangingTheDraft() async throws {
        let probe = HTMLExportProbe()
        let recovery = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { await probe.recordCheckpoint($0) }, candidates: { [] },
            discardConfirmed: { _ in Issue.record("Export must not discard any recovery records.") }
        ))
        let session = WorkspaceSession(source: "# 選択していない原稿", recovery: recovery)
        session.newTab()
        let id = try #require(session.tabs.selectedID)
        let committed = "# か\u{3099}\r\n本文"
        session.applyCommittedSource(committed, to: id)
        let before = session.tabs.recoveryDrafts
        await recovery.waitForCurrentWorker()
        let html = "<!doctype html><h1>書き出し</h1>"
        let destination = self.destination

        #expect(session.canExport)
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        #expect(session.isBusy)
        #expect(session.canEditSource == false)
        #expect(session.canExport == false)
        session.requestOpen()
        session.requestSaveCopy()
        session.requestMarkdownPreview()
        session.requestRecovery()
        session.newTab()
        session.requestExport(.html)
        #expect(session.openRequest == nil)
        #expect(session.saveCopyRequest == nil)
        #expect(session.markdownPreview == nil)
        #expect(session.showsRecovery == false)
        #expect(session.tabs.tabs.count == 2)
        #expect(session.exportRequest?.id == request)
        #expect(session.reserveExitDiscard() == nil)
        let selected = session.tabs.selectedID
        #expect(session.prepareTabClose() == nil)
        #expect(session.pendingDiscard == nil)
        #expect(session.tabs.selectedID == selected)

        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { source in
            await probe.recordSource(source)
            return html
        }, writeHTML: { await probe.recordWrite($0, $1) }))

        #expect(await probe.sources == [Data(committed.utf8)])
        #expect(await probe.writes == [.init(bytes: Data(html.utf8), destination: destination)])
        #expect(session.exportRequest == nil)
        #expect(session.canEditSource)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(committed.utf8) == true)
        #expect(session.tabs.recoveryDrafts == before)
        await recovery.waitForCurrentWorker()
        #expect(await probe.checkpoints == before)
        #expect(session.fileNotice?.contains("書き出しました") == true)
    }

    @Test func missingOptionalImageLeavesTheManuscriptExportable() async throws {
        let domain = "dev.hazakura.tests." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        var options = WritingOptions()
        options.allowExternalFiles = true
        store.saveWritingOptions(options)
        let source = "# 本文\n\n![挿絵](/synthetic/missing.png)"
        let session = WorkspaceSession(source: source, appearanceStore: store)
        session.requestExport(.html)
        let id = try #require(session.exportRequest?.id)
        let probe = HTMLExportProbe()
        await session.writeRequestedExport(id, to: destination, using: .init(writeHTML: { await probe.recordWrite($0, $1) }))
        let written = String(decoding: await probe.writes.first?.bytes ?? Data(), as: UTF8.self)
        #expect(written.contains("本文"))
        #expect(written.contains("挿絵"))
        #expect(session.completedExport?.id == id)
        #expect(session.fileNotice?.contains("1件") == true)
    }

    @Test func finderHandoffUsesOnlyTheCurrentSuccessfulExport() async throws {
        let session = WorkspaceSession(source: "# 初稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource("# 確定した下書き\r\n", to: documentID)
        let before = session.tabs.recoveryDrafts
        let target = URL(fileURLWithPath: "/synthetic/桜の原稿 #1.html")
        var handedOff: [URL] = []
        let selectInFinder: @MainActor @Sendable (URL) -> Void = { handedOff.append($0) }

        session.requestExport(.html)
        let first = try #require(session.exportRequest?.id)
        session.revealExport(first, selectInFinder: selectInFinder)
        #expect(handedOff.isEmpty)
        await session.writeRequestedExport(first, to: target, using: .init(renderHTML: { _ in "<h1>原稿</h1>" }, writeHTML: { _, url in
            #expect(url == target)
            await session.revealExport(first, selectInFinder: selectInFinder)
        }))
        #expect(handedOff.isEmpty)
        let success = try #require(session.completedExport)
        #expect(session.fileNotice?.contains(target.lastPathComponent) == true)
        session.revealExport(UUID(), selectInFinder: selectInFinder)
        #expect(handedOff.isEmpty)
        session.tabs.setComposing(true, in: documentID)
        session.revealExport(success.id, selectInFinder: selectInFinder)
        #expect(handedOff.isEmpty)
        session.tabs.setComposing(false, in: documentID)
        session.revealExport(success.id, selectInFinder: selectInFinder)
        #expect(handedOff == [target])

        session.requestExport(.html)
        let retry = try #require(session.exportRequest?.id)
        #expect(session.completedExport == nil)
        await session.writeRequestedExport(retry, to: target, using: .init(renderHTML: { _ in "<h1>原稿</h1>" }, writeHTML: { _, _ in
            throw SelectedTextCopyWriter.WriteError.alreadyExists
        }))
        #expect(session.completedExport == nil)
        session.revealExport(success.id, selectInFinder: selectInFinder)
        session.revealExport(retry, selectInFinder: selectInFinder)
        #expect(handedOff == [target])

        session.requestExport(.html)
        session.cancelExport(try #require(session.exportRequest?.id))
        #expect(session.completedExport == nil)
        #expect(session.tabs.recoveryDrafts == before && session.tabs.selectedID == documentID)
    }

    @Test(arguments: [WorkspaceMenuLanguage.english, .kana])
    func htmlExportFailureKeepsTheLanguageFromBeforeRendering(_ language: WorkspaceMenuLanguage) async throws {
        let domain = "dev.hazakura.export-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let source = "# 原稿👩‍💻\r\n"
        let session = WorkspaceSession(source: "", appearanceStore: store)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: id)
        let recovery = session.tabs.recoveryDrafts
        session.requestExport(.html)
        let request = try #require(session.exportRequest)
        #expect(request.language == language)
        store.saveMenuLanguage(.japanese)

        await session.writeRequestedExport(request.id, to: destination, using: .init(renderHTML: {
            #expect($0.utf8.elementsEqual(source.utf8))
            throw MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)
        }, writeHTML: { _, _ in Issue.record("A failed render must not publish a file.") }))

        let expected = language == .english
            ? "Could not export HTML. The draft exceeds the 1024 KiB export limit."
            : "HTMLをかきだせませんでした。げんこうがかきだしのじょうげん（1024 KiB）をこえています。"
        #expect(session.fileNotice == expected)
        #expect(session.exportRequest == nil && session.canEditSource)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.recoveryDrafts == recovery)
    }

    @Test func showsTheExportCompositionFailureBeforeTheGenericCompositionBanner() async throws {
        let domain = "dev.hazakura.export-composition-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(.english)
        let session = WorkspaceSession(source: "# 原稿", appearanceStore: store)
        let id = try #require(session.tabs.selectedID)
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        store.saveMenuLanguage(.kana)
        session.tabs.setComposing(true, in: id)
        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))

        #expect(session.exportRequest == nil && session.tabs.isComposing)
        #expect(ScratchWorkspaceView(session: session).banner == "Confirm or cancel text composition, then try exporting HTML again.")
        session.tabs.setComposing(false, in: id)
        session.requestExport(.html)
        let retry = try #require(session.exportRequest)
        #expect(retry.language == .kana)
        #expect(session.fileNotice == nil)
    }

    @Test func unconfirmedAssistBlocksHTMLExportOnlyForTheAffectedTab() async throws {
        let fixture = try UnconfirmedAssistOutputFixture()
        let session = fixture.session
        session.newTab()
        let sibling = try #require(session.tabs.selectedID)
        let siblingSource = "# 別の原稿\r\n"
        session.applyCommittedSource(siblingSource, to: sibling)
        let drafts = session.tabs.recoveryDrafts
        session.selectTab(fixture.documentID)
        try #require(session.tabs.selectedID == fixture.documentID && session.canExport)
        try fixture.markUnconfirmed()

        #expect(session.canExport == false)
        session.requestExport(.html)
        #expect(session.exportRequest == nil)
        // Keep checking the sibling even if a regression incorrectly reserved this request.
        if let rejectedID = session.exportRequest?.id { session.cancelExport(rejectedID) }

        session.selectTab(sibling)
        try #require(session.tabs.selectedID == sibling)
        #expect(session.canExport)
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        let probe = HTMLExportProbe()
        let html = "<h1>別の原稿</h1>"
        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { source in
            await probe.recordSource(source)
            return html
        }, writeHTML: { await probe.recordWrite($0, $1) }))
        #expect(await probe.sources == [Data(siblingSource.utf8)])
        #expect(await probe.writes == [.init(bytes: Data(html.utf8), destination: destination)])
        #expect(session.tabs.recoveryDrafts == drafts)
        fixture.expectProtectedEditUnchanged()
    }

    @Test func unconfirmedAssistBlocksReservedHTMLDestinationAndRendering() async throws {
        let fixture = try UnconfirmedAssistOutputFixture()
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        try #require(session.exportDestinationRequest(request) != nil)
        try fixture.markUnconfirmed()

        #expect(session.exportDestinationRequest(request) == nil)
        // A previously opened picker can still return a destination after authorization changes.
        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))
        #expect(session.exportRequest == nil && session.isBusy == false)
        #expect(session.fileNotice != nil)
        #expect(session.tabs.selectedID == fixture.documentID && session.tabs.recoveryDrafts == drafts)
        fixture.expectProtectedEditUnchanged()
    }

    @Test func unconfirmedAssistDuringHTMLRenderingPreventsPublication() async throws {
        let fixture = try UnconfirmedAssistOutputFixture()
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        let probe = HTMLExportProbe()
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)

        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { source in
            await probe.recordSource(source)
            try await fixture.markUnconfirmed()
            return "<h1>確定版から生成したHTML</h1>"
        }, writeHTML: { await probe.recordWrite($0, $1) }))

        #expect(await probe.sources == [Data(fixture.committed.utf8)])
        #expect(await probe.writes.isEmpty)
        #expect(session.exportRequest == nil && session.isBusy == false)
        #expect(session.fileNotice != nil)
        #expect(session.tabs.selectedID == fixture.documentID && session.tabs.recoveryDrafts == drafts)
        fixture.expectProtectedEditUnchanged()
    }

    @Test func nativeCompositionBlocksRequestsForEveryExportFormat() throws {
        let (session, window, view) = try nativeExportFixture()
        defer { window.close() }
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        #expect(!session.canExport)
        for format in [WorkspaceSession.ExportFormat.html, .pdf, .epub] {
            session.requestExport(format)
            #expect(session.exportRequest == nil)
            if let id = session.exportRequest?.id { session.cancelExport(id) }
        }
        #expect(view.hasMarkedText())
        #expect(window.firstResponder === view)
    }

    @Test func nativeCompositionBeforeTheDestinationAndRenderRejectsTheExport() async throws {
        let (session, window, view) = try nativeExportFixture()
        defer { window.close() }
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        #expect(session.exportDestinationRequest(request) != nil)
        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)

        #expect(session.exportDestinationRequest(request) == nil)
        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))
        #expect(!session.isBusy)
        #expect(session.fileNotice != nil)
        #expect(view.hasMarkedText())
    }

    @Test func nativeCompositionDuringRenderPreventsPublishingTheCapturedOutput() async throws {
        let (session, window, view) = try nativeExportFixture()
        defer { window.close() }
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("# 確定原稿\r\n", to: id)
        let drafts = session.tabs.recoveryDrafts
        let suspension = ExportSuspension()
        let probe = HTMLExportProbe()
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        let task = Task { @MainActor in
            await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { source in
                await probe.recordSource(source)
                await suspension.pause()
                return "<p>確定原稿</p>"
            }, writeHTML: { await probe.recordWrite($0, $1) }))
            suspension.resume()
        }
        await suspension.waitForPause()
        markText(in: view)
        #expect(view.hasMarkedText() && !session.tabs.isComposing)
        let ranges = [view.selectedRange(), view.markedRange()]
        suspension.resume()
        await task.value
        #expect(await probe.sources == [Data("# 確定原稿\r\n".utf8)])
        #expect(await probe.writes.isEmpty)
        #expect(session.fileNotice?.contains("変換") == true)
        #expect(!session.isBusy)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(view.hasMarkedText())
        #expect([view.selectedRange(), view.markedRange()] == ranges)
        #expect(window.firstResponder === view)
    }

    @Test(arguments: [false, true])
    func nativeCompositionBlocksSingleEPUBMetadataConfirmationAndDestinationSelection(afterConfirmation: Bool) throws {
        let (session, window, view) = try nativeExportFixture()
        defer { window.close() }
        let selected = try #require(session.tabs.selectedID)
        let drafts = session.tabs.recoveryDrafts
        session.requestExport(.epub)
        let request = try #require(session.epubMetadataRequestID)
        if afterConfirmation {
            try #require(session.confirmEPUBMetadata(request, metadata: .standard))
        }
        markText(in: view)
        try #require(view.hasMarkedText() && session.tabs.isComposing == false)
        let ranges = [view.selectedRange(), view.markedRange()]

        if afterConfirmation {
            session.startPickingExportDestination(request)
        } else {
            #expect(session.confirmEPUBMetadata(request, metadata: .standard) == false)
        }
        #expect(session.exportRequest == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.fileNotice?.contains("変換") == true)
        #expect(session.tabs.selectedID == selected)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(view.hasMarkedText())
        #expect([view.selectedRange(), view.markedRange()] == ranges)
        #expect(window.firstResponder === view)
    }

    @Test(arguments: [false, true])
    func nativeCompositionBlocksBookExportHandoffAndLaterPicker(afterConfirmation: Bool) throws {
        let (session, window, view) = try nativeExportFixture()
        defer { window.close() }
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        session.requestBookPreview()
        let preview = try #require(session.bookPreviewRequest?.id)
        try #require(session.confirmBookPreview(preview, orderedTabIDs: [first, second]) != nil)

        markText(in: view)
        try #require(view.hasMarkedText() && !session.tabs.isComposing)
        #expect(!session.prepareBookEPUB(preview))
        #expect(session.bookPreviewRequest?.id == preview)
        #expect(session.exportRequest == nil)

        view.unmarkText()
        try #require(session.prepareBookEPUB(preview))
        let request = try #require(session.exportRequest?.id)
        if afterConfirmation {
            session.startBookExportMetadata(request)
            try #require(session.confirmEPUBMetadata(request, metadata: .standard))
        }
        markText(in: view)
        try #require(view.hasMarkedText() && session.tabs.isComposing == false)
        if afterConfirmation {
            session.startPickingExportDestination(request)
        } else {
            session.startBookExportMetadata(request)
        }
        #expect(session.epubMetadataRequestID == nil)
        #expect(session.exportPickerID == nil)
        #expect(session.isBusy == false)
        #expect(session.fileNotice?.contains("変換") == true)
        #expect(view.hasMarkedText())
    }

    private func nativeExportFixture(session: WorkspaceSession = WorkspaceSession(source: "# 原稿")) throws -> (WorkspaceSession, NSWindow, NSTextView) {
        _ = NSApplication.shared
        let window = ExportTestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        session.window = window
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        return (session, window, view)
    }

    private func markText(in view: NSTextView) {
        view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // Exercise the post-render guard with a real first responder, without ordering a window on screen.
    private final class ExportTestWindow: NSWindow {
        override var isVisible: Bool { true }
    }

    @Test func noRequestDuringCompositionOrAnotherOperationOrWithNoTab() throws {
        let session = WorkspaceSession(source: "# 原稿")
        let id = try #require(session.tabs.selectedID)
        session.tabs.setComposing(true, in: id)
        #expect(session.canExport == false)
        session.requestExport(.html)
        #expect(session.exportRequest == nil)
        session.tabs.setComposing(false, in: id)

        session.requestSaveCopy()
        let copy = try #require(session.saveCopyRequest?.id)
        session.requestExport(.html)
        #expect(session.canExport == false)
        #expect(session.exportRequest == nil)
        session.cancelSaveCopy(copy)
        let closed = session.tabs.requestCloseSelected()
        #expect(closed == .closed)
        session.requestExport(.html)
        #expect(session.canExport == false)
        #expect(session.exportRequest == nil)
    }

    @Test func aStalePickerCannotCancelOrExecuteANewerRequest() async throws {
        let session = WorkspaceSession(source: "# 原稿")
        session.requestExport(.html)
        let first = try #require(session.exportRequest?.id)
        session.cancelExport(first)
        #expect(session.isBusy == false)
        session.requestExport(.html)
        let second = try #require(session.exportRequest?.id)
        #expect(first != second)

        session.cancelExport(first)
        await session.writeRequestedExport(first, to: destination, using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))
        #expect(session.exportRequest?.id == second)
        #expect(session.fileNotice == nil)
        session.cancelExport(second)
        #expect(session.isBusy == false)
    }

    enum SourceChange: CaseIterable, Sendable { case revision, tab, composition }

    @Test(arguments: SourceChange.allCases, [false, true])
    func staleSourceIsRejectedBeforeRenderAndAfterItsSuspension(_ change: SourceChange, _ whileRendering: Bool) async throws {
        let source = "# 原稿"
        let session = WorkspaceSession(source: source)
        session.newTab()
        let selected = try #require(session.tabs.selectedID)
        let other = try #require(session.tabs.tabs.first?.id)
        session.applyCommittedSource(source, to: selected)
        // Give both tabs the same revision; identity must be checked independently.
        session.applyCommittedSource("# 別の原稿", to: other)
        #expect(session.tabs.tabs.map(\.document.revision) == [1, 1])
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)

        func mutateSource() {
            switch change {
            case .revision:
                // Typing then undo still invalidates the captured committed revision.
                session.applyCommittedSource("# 変更", to: selected)
                session.applyCommittedSource(source, to: selected)
            case .tab:
                session.tabs.select(other)
            case .composition:
                session.tabs.setComposing(true, in: selected)
            }
        }

        if whileRendering {
            let suspension = ExportSuspension()
            defer { suspension.resume() }
            let task = Task { @MainActor in
                await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { _ in
                    await suspension.pause()
                    return "<p>旧版</p>"
                }, writeHTML: unexpectedWrite))
                suspension.resume()
            }
            await suspension.waitForPause()
            #expect(session.exportRequest?.id == request)
            mutateSource()
            suspension.resume()
            await task.value
        } else {
            mutateSource()
            await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))
        }
        #expect(session.exportRequest == nil)
        #expect(session.fileNotice?.contains("原稿") == true)
    }

    @Test func renderErrorFromAnObsoleteRevisionDoesNotReplaceTheStaleSourceNotice() async throws {
        let session = WorkspaceSession(source: "# 原稿")
        let documentID = try #require(session.tabs.selectedID)
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        let suspension = ExportSuspension()
        defer { suspension.resume() }
        let task = Task { @MainActor in
            await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { _ in
                await suspension.pause()
                throw MarkdownHTMLExport.ExportError.tooLarge
            }, writeHTML: unexpectedWrite))
            suspension.resume()
        }
        await suspension.waitForPause()
        session.applyCommittedSource("# 更新後", to: documentID)
        suspension.resume()
        await task.value

        #expect(session.exportRequest == nil)
        #expect(session.fileNotice?.contains("原稿の状態が変わった") == true)
        #expect(session.fileNotice?.contains("上限") == false)
    }

    @Test(arguments: [false, true])
    func cancellationBeforeWritingLeavesNoOutput(_ byTask: Bool) async throws {
        let session = WorkspaceSession(source: "# 原稿")
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        #expect(session.cancellableExportRenderID == nil)
        session.cancelExportRendering(request)
        #expect(session.exportRequest?.id == request)
        let suspension = ExportSuspension()
        defer { suspension.resume() }
        let task = Task { @MainActor in
            await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { _ in
                await suspension.pause()
                // Even if the renderer observes cancellation but still returns useful bytes,
                // the request must not publish them.
                #expect(Task.isCancelled)
                return "<p>未確定</p>"
            }, writeHTML: unexpectedWrite))
            suspension.resume()
        }
        await suspension.waitForPause()
        #expect(session.cancellableExportRenderID == request)
        #expect(!session.isFinishingCancelledExport)
        if byTask {
            task.cancel()
        } else {
            session.cancelExportRendering(UUID())
            #expect(session.cancellableExportRenderID == request)
            session.cancelExportRendering(request)
            #expect(session.cancellableExportRenderID == nil)
            #expect(session.isFinishingCancelledExport)
            #expect(session.isBusy)
            #expect(!session.canEditSource)
            session.requestExport(.html)
            #expect(session.exportRequest?.id == request)
        }
        suspension.resume()
        await task.value
        #expect(!session.isBusy && !session.isFinishingCancelledExport)
        #expect(session.fileNotice == nil)
    }

    @Test func reservesOneExecutorThroughRenderAndWriteAndKeepsSuccessAfterShipping() async throws {
        let session = WorkspaceSession(source: "# 原稿")
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        let render = ExportSuspension()
        let write = ExportSuspension()
        defer { render.resume(); write.resume() }
        let probe = HTMLExportProbe()
        let task = Task { @MainActor in
            await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { source in
                await probe.recordSource(source)
                await render.pause()
                return "<p>確定</p>"
            }, writeHTML: { source, url in
                await probe.recordWrite(source, url)
                // Model an already published file whose publisher has not returned yet.
                await write.pause()
            }))
            render.resume()
            write.resume()
        }
        await render.waitForPause()
        #expect(session.isBusy)
        #expect(session.canEditSource == false)
        #expect(session.reserveExitDiscard() == nil)
        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))
        render.resume()

        await write.waitForPause()
        #expect(session.isBusy)
        #expect(session.canEditSource == false)
        #expect(session.reserveExitDiscard() == nil)
        #expect(session.cancellableExportRenderID == nil)
        session.cancelExportRendering(request)
        #expect(!session.isFinishingCancelledExport)
        session.cancelExport(request)
        #expect(session.exportRequest?.id == request)
        await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))
        task.cancel()
        write.resume()
        await task.value
        #expect(await probe.sources.count == 1)
        #expect(await probe.writes.count == 1)
        #expect(session.isBusy == false)
        #expect(session.fileNotice?.contains("書き出しました") == true)
    }

    @Test(arguments: ["/synthetic/export", "/synthetic/export.htm", "/synthetic/export.html.md", "/synthetic/export.html/"])
    func rejectsWrongOrMissingExtensionsWithoutSubstitutingAPath(_ path: String) async throws {
        let session = WorkspaceSession(source: "# 原稿")
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        await session.writeRequestedExport(request, to: URL(fileURLWithPath: path),
                                               using: .init(renderHTML: unexpectedRender, writeHTML: unexpectedWrite))
        #expect(session.fileNotice?.contains(".html") == true)
        #expect(session.isBusy == false)
    }

    @Test(arguments: [
        "file://example.invalid/synthetic/export.html",
        "file:///synthetic/export.html?draft=1",
        "file:///synthetic/export.html#preview",
        "file:///synthetic%2Fother/export.html",
    ], [WorkspaceSession.ExportFormat.html, .pdf, .epub])
    func rejectsInvalidDestinationURLsBeforeRendering(_ address: String, _ format: WorkspaceSession.ExportFormat) async throws {
        let filename = "export.\(format.rawValue)"
        let url = try #require(URL(string: address.replacingOccurrences(of: "export.html", with: filename)))
        let session = WorkspaceSession(source: "# 原稿")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("# 未保存の確定原稿", to: id)
        let drafts = session.tabs.recoveryDrafts
        session.requestExport(format)
        let request = try #require(session.exportRequest?.id)
        if format == .epub {
            try #require(session.confirmEPUBMetadata(request, metadata: .standard))
            session.startPickingExportDestination(request)
        }
        try #require(session.exportPickerID == request)

        await session.writeRequestedExport(request, to: url, using: .init(
            renderHTML: unexpectedRender, writeHTML: unexpectedWrite,
            renderPDF: { _ in Issue.record("An invalid URL cannot start PDF generation."); throw CancellationError() },
            writePDF: { _, _ in Issue.record("An invalid URL cannot reach the PDF writer.") },
            renderEPUB: { _, _, _ in Issue.record("An invalid URL cannot start EPUB generation."); throw CancellationError() },
            writeEPUB: { _, _ in Issue.record("An invalid URL cannot reach the EPUB writer.") }
        ))

        #expect(session.fileNotice?.contains("ローカルの保存先を選んでください") == true)
        #expect(session.fileNotice?.contains(filename) == false)
        #expect(!session.isBusy && session.canExport)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test func mapsRenderAndWriterErrorsWithoutDisclosingPaths() async throws {
        let session = WorkspaceSession(source: "# 原稿")
        for failure in [MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge), .tooLarge] {
            session.requestExport(.html)
            let request = try #require(session.exportRequest?.id)
            await session.writeRequestedExport(request, to: destination, using: .init(renderHTML: { _ in throw failure }, writeHTML: unexpectedWrite))
            #expect(session.fileNotice?.contains("上限") == true)
            #expect(session.isBusy == false)
        }
        session.requestExport(.html)
        let request = try #require(session.exportRequest?.id)
        let privatePath = "/synthetic/private/example.html"
        await session.writeRequestedExport(request, to: URL(fileURLWithPath: privatePath), using: .init(renderHTML: { _ in "<p>確定</p>" }, writeHTML: { _, _ in
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSFilePathErrorKey: privatePath])
        }))
        let notice = try #require(session.fileNotice)
        #expect(notice.contains("書き出せませんでした"))
        #expect(notice.contains(privatePath) == false)
        #expect(notice.contains("example.html") == false)
        #expect(session.canExport)
    }

    @Test(arguments: [200 * 1_024, 1_024 * 1_024 + 1])
    func realHTMLExportOfLongJapaneseDraftPreservesEditingAndSavedState(_ sourceBytes: Int) async throws {
        let paragraph = "春の庭にやわらかな光が差し、桜の枝の向こうで小鳥が鳴きました。風に揺れる花びらを見ながら、今日の出来事を静かに書き留めます。"
        let block = paragraph + "\r\n\r\n"
        let firstHeading = "長い合成原稿"
        let lastHeading = "末尾の合成見出し"
        let start = "# \(firstHeading)\r\n\r\n"
        let end = "\r\n\r\n## \(lastHeading)\r\n"
        let (repetitions, remainder) = (sourceBytes - start.utf8.count - end.utf8.count)
            .quotientAndRemainder(dividingBy: block.utf8.count)
        // Fix the UTF-8 size independently of the paragraph/block budget, including the one-byte overflow case.
        let padding = String(repeating: "補", count: remainder / 3) + String(repeating: "x", count: remainder % 3)
        let source = start + String(repeating: block, count: repetitions) + padding + end
        try #require(source.utf8.count == sourceBytes)
        try #require(repetitions + 3 < 12_000)

        let folder = try temporaryExportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "original.md")
        let output = folder.appending(path: "export.html")
        let savedHeading = "保存版だけの見出し"
        let siblingHeading = "別のタブの見出し"
        let savedBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# \(savedHeading)\r\n".utf8)
        try savedBytes.write(to: original, options: .withoutOverwriting)
        try #require(FileManager.default.fileExists(atPath: output.path) == false)

        let probe = HTMLExportProbe()
        let recovery = RecoveryCheckpointQueue(backend: .init(
            checkpoint: { await probe.recordCheckpoint($0) }, candidates: { [] },
            discardConfirmed: { _ in Issue.record("Export must not discard any recovery records.") },
            discardExact: { _ in Issue.record("Export must not retire any recovery records."); return false }
        ))
        let session = WorkspaceSession(source: "# \(siblingHeading)", recovery: recovery)
        session.requestOpenForEditing()
        let open = try #require(session.openRequest)
        await session.openSelectedFileForEditing(open) { _ in SelectedOpenAccess(url: original, needsStop: false) }
        let opened = try #require(session.tabs.selectedTab)
        let baseline = try #require(opened.originalSaveBaseline)
        try #require(opened.isDirty == false && baseline.originalBytes == savedBytes)
        let (_, window, editor) = try nativeExportFixture(session: session)
        defer { window.close() }
        session.applyCommittedSource(source, to: opened.id)
        editor.string = source
        let selection = (source as NSString).range(of: lastHeading)
        editor.setSelectedRange(selection)
        try #require(selection.length > 0 && editor.selectedRange() == selection)
        let draft = try #require(session.tabs.recoveryDraft(for: opened.id))
        let tabIDs = session.tabs.tabs.map(\.id)
        await recovery.waitForCurrentWorker()
        try #require(recovery.hasCheckpointed(draft))

        session.requestExport(.html)
        let request: UUID?
        if sourceBytes > 1_024 * 1_024 {
            #expect(session.exportRequest == nil)
            #expect(session.epubMetadataRequestID == nil)
            #expect(session.exportPickerID == nil)
            #expect(session.fileNotice?.contains("1024 KiB") == true)
            #expect(session.completedExport == nil)
            request = nil
        } else {
            let picker = try #require(session.exportPickerID)
            try #require(session.exportDestinationRequest(picker) != nil)
            await session.writeRequestedExport(picker, to: output)
            request = picker
        }

        #expect(session.exportRequest == nil && session.isBusy == false && session.canEditSource)
        #expect(session.tabs.selectedID == opened.id && session.tabs.tabs.map(\.id) == tabIDs)
        #expect(window.firstResponder === editor && editor.selectedRange() == selection)
        #expect(editor.string.utf8.elementsEqual(source.utf8))
        let after = try #require(session.tabs.selectedTab)
        #expect(after.document.source.utf8.elementsEqual(source.utf8))
        #expect(after.document.revision == draft.revision && after.isDirty)
        #expect(after.originalSaveBaseline?.version == baseline.version)
        #expect(after.originalSaveBaseline?.originalBytes == savedBytes)
        #expect(try Data(contentsOf: original) == savedBytes)
        #expect(session.tabs.recoveryDrafts == [draft])
        await recovery.waitForCurrentWorker()
        #expect(await probe.checkpoints == [draft])

        if let request {
            #expect(session.completedExport?.id == request)
            let contents = try Data(contentsOf: output)
            let html = try #require(String(data: contents, encoding: .utf8))
            let paragraphCount = html.components(separatedBy: "<p>\(paragraph)</p>").count - 1
            #expect(paragraphCount == repetitions)
            #expect(html.contains("<h1>\(firstHeading)</h1>"))
            #expect(html.contains("<h2>\(lastHeading)</h2>"))
            #expect(html.contains(savedHeading) == false && html.contains(siblingHeading) == false)
        } else {
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [original.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func realWriterExportsTheOpenedSnapshotAndRefusesExistingOrLinkedDestinations(_ utf16: Bool) async throws {
        let folder = try temporaryExportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let opened = folder.appending(path: "original.html")
        let exported = folder.appending(path: "export.html")
        let linked = folder.appending(path: "link.html")
        let source = "# 開いた時点\r\n\r\n確定原文"
        let initial = utf16
            ? Data([0xFE, 0xFF]) + (try #require(source.data(using: .utf16BigEndian)))
            : Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8)
        try initial.write(to: opened)
        let snapshot = try await SelectedTextFile.read(from: opened)
        let session = WorkspaceSession(source: "# 非選択")
        let openedID = session.tabs.openReadOnly(snapshot)
        let readOnly = try #require(openedID)
        let external = Data("# 外部の更新".utf8)
        try external.write(to: opened, options: .atomic)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: opened)

        for item in [opened, linked, exported] {
            #expect(session.canExport)
            session.requestExport(.html)
            let request = try #require(session.exportRequest?.id)
            await session.writeRequestedExport(request, to: item)
            if item != exported {
                #expect(session.fileNotice?.contains("既に") == true)
                #expect(try Data(contentsOf: opened) == external)
            }
        }
        let contents = try Data(contentsOf: exported)
        let html = String(decoding: contents, as: UTF8.self)
        #expect(html.contains("開いた時点"))
        #expect(html.contains("確定原文"))
        #expect(html.contains("外部の更新") == false)
        #expect(html.contains("非選択") == false)
        #expect(contents.starts(with: [0xEF, 0xBB, 0xBF]) == false)

        let sentinel = Data("existing destination".utf8)
        try sentinel.write(to: exported)
        session.requestExport(.html)
        let retry = try #require(session.exportRequest?.id)
        await session.writeRequestedExport(retry, to: exported)
        #expect(session.fileNotice?.contains("既に") == true)
        #expect(try Data(contentsOf: exported) == sentinel)
        #expect(try Data(contentsOf: opened) == external)
        #expect(session.tabs.selectedID == readOnly)
        #expect(session.tabs.selectedTab?.selectedFile?.originalBytes == initial)
        #expect(session.tabs.recoveryDrafts.isEmpty)
    }

    private func temporaryExportFolder() throws -> URL {
        let real = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(real)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-html-workspace-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }
}

private func unexpectedRender(_ source: String) async throws -> String {
    Issue.record("The renderer must not be invoked.")
    throw CancellationError()
}

private func unexpectedWrite(_ html: String, _ url: URL) async throws {
    Issue.record("The writer must not be invoked.")
}

private actor HTMLExportProbe {
    struct Write: Equatable {
        let bytes: Data
        let destination: URL
    }

    private(set) var sources: [Data] = []
    private(set) var writes: [Write] = []
    private(set) var checkpoints: [RecoveryDraft] = []

    func recordSource(_ source: String) { sources.append(Data(source.utf8)) }
    func recordCheckpoint(_ draft: RecoveryDraft) { checkpoints.append(draft) }

    func recordWrite(_ html: String, _ destination: URL) {
        writes.append(Write(bytes: Data(html.utf8), destination: destination))
    }
}

struct ExportSuspension: Sendable {
    private let began = AsyncStream<Void>.makeStream()
    private let unblock = AsyncStream<Void>.makeStream()

    func pause() async {
        began.continuation.finish()
        for await _ in unblock.stream {}
    }

    func waitForPause() async { for await _ in began.stream {} }

    func resume() {
        began.continuation.finish()
        unblock.continuation.finish()
    }
}
