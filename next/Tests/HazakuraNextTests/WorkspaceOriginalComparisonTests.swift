import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceOriginalComparisonTests {
    @Test func longDiskLineRemainsComparableWithoutOpeningANativeTab() async throws {
        try await withOriginal { url, _, session, documentID in
            session.applyCommittedSource("手元の原稿\n", to: documentID)
            let drafts = session.tabs.recoveryDrafts
            let bytes = Data(repeating: 0x61, count: EditorSourceAdmission.maximumParagraphBytes + 1)
            try bytes.write(to: url)
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { _ in try await SelectedTextFile.read(from: url) }
            let report = try #require(session.comparisonReport)
            #expect(report.comparison.disk.originalBytes == bytes)
            #expect(report.diskTabRejection == .paragraphTooLong)
            #expect(!session.canOpenComparedDisk(id))
            #expect(session.openComparedDisk(id) == nil)
            #expect(session.comparisonReport?.id == id)
            #expect(session.tabs.selectedID == documentID)
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func comparisonKeepsOpeningDiskAndDraftVersionsWithoutWritingAnyOfThem() async throws {
        try await withOriginal { url, baseline, session, documentID in
            let edited = "手元の編集\n"
            session.applyCommittedSource(edited, to: documentID)
            let external = Data("\u{FEFF}外部変更\r\n".utf8)
            try external.write(to: url)
            let recoveryBefore = session.tabs.recoveryDrafts

            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            #expect(session.isBusy)
            #expect(!session.canEditSource)
            session.requestSaveCopy()
            #expect(session.saveCopyRequest == nil)
            await session.readOriginalComparison(id) { _ in try await SelectedTextFile.read(from: url) }

            let report = try #require(session.comparisonReport)
            #expect(report.id == id)
            #expect(report.comparison.diskStatus == .modified)
            #expect(report.comparison.baseline.originalBytes == baseline.originalBytes)
            #expect(report.comparison.disk.originalBytes == external)
            #expect(report.comparison.draftSource == edited)
            #expect(report.comparison.draftByteStatus == .compared(matchesBaseline: false, matchesDisk: false))
            #expect(try Data(contentsOf: url) == external)
            #expect(session.tabs.recoveryDrafts == recoveryBefore)
            #expect(session.tabs.selectedID == documentID)
            #expect(session.isBusy)
            session.dismissOriginalComparison(id)
            #expect(!session.isBusy)
            #expect(session.canEditSource)
        }
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases, [false, true])
    func comparisonUsesOneSavedLanguageForThePickerAndReport(_ language: WorkspaceMenuLanguage, inPane: Bool) async throws {
        let domain = "dev.hazakura.compare-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        try await withOriginal(appearanceStore: store) { url, baseline, session, documentID in
            let draft = "# 原稿👩‍💻\r\n"
            session.applyCommittedSource(draft, to: documentID)
            if inPane {
                session.requestOriginalComparison(fromPane: try #require(session.markdownPreviewRevision))
            } else {
                session.requestOriginalComparison()
            }
            let id = try #require(session.comparisonRequestID)
            #expect(session.originalComparisonLanguage(for: UUID()) == nil)
            store.saveMenuLanguage(language == .japanese ? .english : .japanese)
            await session.readOriginalComparison(id) { _ in
                #expect(session.originalComparisonLanguage(for: id) == language)
                return try await SelectedTextFile.read(from: url)
            }
            let report = try #require(inPane ? session.paneComparisonReport : session.comparisonReport)
            if inPane {
                #expect(report.initialPaneDiffPair == .baselineToDisk)
            } else {
                #expect(report.initialSheetDiffPair == nil)
            }
            #expect(report.language == language)
            #expect(session.originalComparisonLanguage(for: id) == nil)
            #expect(report.comparison.draftSource.utf8.elementsEqual(draft.utf8))
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
        }
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func comparisonReadsModifiedOriginalWithTheOpeningEncoding(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        try await withOriginal(legacy: encoding) { url, baseline, session, documentID in
            let edited = "日本\r\n"
            session.applyCommittedSource(edited, to: documentID)
            let recovery = session.tabs.recoveryDrafts
            let bytes = Data(encoding == .shiftJIS ? [0x96, 0x7B, 0x0A] : [0xCB, 0xDC, 0x0A])
            try bytes.write(to: url)
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { requested in
                #expect(requested == encoding)
                #expect(session.canReadComparisonSelection(id))
                return try await SelectedTextFile.read(from: url, legacyEncoding: #require(requested))
            }
            let comparison = try #require(session.comparisonReport).comparison
            #expect(comparison.diskStatus == .modified)
            #expect(comparison.baseline.source == "日\r\n" && comparison.disk.source == "本\n")
            #expect(comparison.baseline.originalBytes == baseline.originalBytes && comparison.disk.originalBytes == bytes)
            #expect(comparison.draftSource == edited)
            #expect(session.tabs.selectedID == documentID && session.tabs.recoveryDrafts == recovery)
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test(arguments: [false, true])
    func legacyComparisonRejectsUnicodeWithoutFallback(_ selectedReadUsesWrongDecoder: Bool) async throws {
        try await withOriginal(legacy: .eucJP) { url, _, session, documentID in
            let bytes = Data("\u{FEFF}外部変更\n".utf8)
            try bytes.write(to: url)
            session.applyCommittedSource("手元の編集", to: documentID)
            let recovery = session.tabs.recoveryDrafts
            session.requestOriginalComparison(fromPane: try #require(session.markdownPreviewRevision))
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { requested in
                let encoding = try #require(requested)
                if selectedReadUsesWrongDecoder { return try await SelectedTextFile.read(from: url) }
                return try await SelectedTextFile.read(from: url, legacyEncoding: encoding)
            }
            #expect(session.paneComparisonReport == nil && session.comparisonReport == nil && !session.isBusy)
            #expect(session.fileNotice?.contains("指定した文字コード") == true)
            #expect(session.tabs.selectedID == documentID && session.tabs.recoveryDrafts == recovery)
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test(arguments: [true, false])
    func paneComparisonDoesNotBlockEditingAndIsReleasedOnRevisionOrTabChange(edit: Bool) async throws {
        try await withOriginal { url, _, session, documentID in
            let draft = "比較時点の編集\n"
            session.applyCommittedSource(draft, to: documentID)
            let disk = Data("ディスクの更新\r\n".utf8)
            try disk.write(to: url)
            let drafts = session.tabs.recoveryDrafts
            session.requestOriginalComparison(fromPane: try #require(session.markdownPreviewRevision))
            let id = try #require(session.comparisonRequestID)
            #expect(session.isBusy && !session.canEditSource)
            await session.readOriginalComparison(id) { _ in try await SelectedTextFile.read(from: url) }

            let report = try #require(session.paneComparisonReport)
            #expect(report.id == id && report.comparison.draftSource == draft)
            #expect(report.comparison.disk.originalBytes == disk)
            #expect(session.comparisonReport == nil)
            #expect(!session.isBusy && session.canEditSource)
            #expect(!session.canOpenComparedDisk(id))
            session.dismissPaneComparison(UUID())
            #expect(session.paneComparisonReport?.id == id)
            #expect(session.tabs.recoveryDrafts == drafts)

            if edit {
                session.applyCommittedSource("後続の編集", to: documentID)
                #expect(session.tabs.selectedTab?.document.source == "後続の編集")
            } else {
                session.newTab()
                #expect(session.tabs.selectedID != documentID)
                session.selectTab(documentID)
                #expect(session.tabs.recoveryDrafts == drafts)
            }
            #expect(session.paneComparisonReport == nil)
            #expect(try Data(contentsOf: url) == disk)
        }
    }

    @Test(arguments: [false, true])
    func hidingThePaneDiscardsTheComparisonEvenWhenReopened(_ focused: Bool) async throws {
        try await withOriginal { url, baseline, session, documentID in
            let offered = try #require(session.markdownPreviewRevision)
            let drafts = session.tabs.recoveryDrafts
            session.requestOriginalComparison(fromPane: offered)
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { _ in baseline }
            try #require(session.paneComparisonReport?.id == id)

            if focused { session.toggleZenMode() } else { session.toggleSidePane(.preview) }
            try #require(session.workspacePaneLayout(width: 900).previewWidth == nil)
            #expect(session.paneComparisonReport == nil)
            if focused { session.toggleZenMode() } else { session.toggleSidePane(.preview) }
            #expect(session.paneComparisonReport == nil)
            // Explicit hide/reopen must retire the old controls even before a layout callback.
            #expect(!session.canOfferPaneOriginalComparison(for: offered))
            let fresh = try #require(session.markdownPreviewRevision)
            #expect(session.canOfferPaneOriginalComparison(for: fresh))
            #expect(session.tabs.selectedID == documentID && session.tabs.recoveryDrafts == drafts)
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
        }
    }

    @Test func aHiddenPreviewLayoutRejectsPaneActionsWithoutDisablingTheMenu() async throws {
        try await withOriginal { url, baseline, session, documentID in
            session.workspacePreviewLayoutChanged(width: 800)
            let offered = try #require(session.markdownPreviewRevision)
            try #require(session.canOfferPaneOriginalComparison(for: offered))
            let drafts = session.tabs.recoveryDrafts

            session.workspacePreviewLayoutChanged(width: 799)
            try #require(session.showsSidePane(.preview) && !session.isZenMode)
            #expect(!session.canOfferMarkdownPaneAction(for: offered))
            #expect(session.captureManualMarkdownPanePreview(for: offered) == nil)
            #expect(session.captureLiveMarkdownPreview(for: offered) == nil)
            session.requestMarkdownPreview(fromPane: offered)
            #expect(session.markdownPreview == nil)
            session.requestOriginalComparison(fromPane: offered)
            #expect(session.comparisonRequestID == nil && !session.isBusy)
            #expect(session.tabs.selectedID == documentID && session.tabs.recoveryDrafts == drafts)
            #expect(try Data(contentsOf: url) == baseline.originalBytes)

            session.requestMarkdownPreview()
            let reader = try #require(session.markdownPreview)
            session.dismissMarkdownPreview(reader.id)
            session.requestOriginalComparison()
            let sheet = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(sheet) { _ in baseline }
            try #require(session.comparisonReport?.id == sheet)
            session.dismissOriginalComparison(sheet)

            // A fresh action can start after the view reports that the pane fits again.
            session.workspacePreviewLayoutChanged(width: 800)
            let fresh = try #require(session.markdownPreviewRevision)
            #expect(fresh.documentID == offered.documentID && fresh.revision == offered.revision)
            #expect(session.captureManualMarkdownPanePreview(for: offered) == nil)
            session.requestMarkdownPreview(fromPane: offered)
            #expect(session.markdownPreview == nil)
            if let reader = session.markdownPreview { session.dismissMarkdownPreview(reader.id) }
            session.requestOriginalComparison(fromPane: offered)
            #expect(session.comparisonRequestID == nil)
            if let request = session.comparisonRequestID { session.cancelOriginalComparison(request) }
            session.requestOriginalComparison(fromPane: fresh)
            let reopened = try #require(session.comparisonRequestID)
            #expect(session.workspacePreviewLayoutChanged(width: nil) == reopened)
            session.requestOriginalComparison(fromPane: offered)
            #expect(session.comparisonRequestID == nil && !session.isBusy)
        }
    }

    @Test func narrowingDiscardsOnlyTheComparisonThatNeedsTheRightPane() async throws {
        try await withOriginal { _, baseline, session, _ in
            let offered = try #require(session.markdownPreviewRevision)
            session.requestOriginalComparison(fromPane: offered)
            let paneID = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(paneID) { _ in baseline }
            try #require(session.paneComparisonReport?.id == paneID)
            #expect(session.workspacePreviewLayoutChanged(width: 800) == nil)
            #expect(session.paneComparisonReport?.id == paneID)

            session.requestOriginalComparison()
            let sheetID = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(sheetID) { _ in baseline }
            try #require(session.comparisonReport?.id == sheetID)
            #expect(session.workspacePreviewLayoutChanged(width: 799) == nil)
            #expect(session.paneComparisonReport == nil)
            #expect(session.comparisonReport?.id == sheetID)
            #expect(session.workspacePreviewLayoutChanged(width: 800) == nil)
            #expect(session.paneComparisonReport == nil)
        }
    }

    @Test(arguments: [false, true])
    func narrowingInvalidatesAWaitingPaneComparisonButKeepsItsReadSlot(_ comparing: Bool) async throws {
        try await withOriginal { _, baseline, session, _ in
            let offered = try #require(session.markdownPreviewRevision)
            let drafts = session.tabs.recoveryDrafts
            session.requestOriginalComparison(fromPane: offered)
            let id = try #require(session.comparisonRequestID)

            @MainActor func narrow() {
                #expect(session.workspacePreviewLayoutChanged(width: 799) == id)
                #expect(session.comparisonRequestID == nil)
                #expect(session.isFinishingCancelledComparison && session.isBusy)
                #expect(!session.canReadComparisonSelection(id))
                session.requestOriginalComparison()
                #expect(session.comparisonRequestID == nil)
            }

            await session.readOriginalComparison(id, using: { _ in
                if !comparing { narrow() }
                return baseline
            }, compare: { old, disk, source in
                #expect(comparing)
                narrow()
                return OriginalFileComparison(baseline: old, disk: disk, draftSource: source)
            })
            #expect(session.paneComparisonReport == nil && session.comparisonReport == nil)
            #expect(!session.isBusy && session.canEditSource)
            #expect(session.markdownPreviewRevision == nil && session.tabs.recoveryDrafts == drafts)
            #expect(session.tabs.selectedTab?.document.revision == offered.revision)

            session.requestOriginalComparison()
            let sheetID = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(sheetID) { _ in
                #expect(session.workspacePreviewLayoutChanged(width: 799) == nil)
                #expect(session.canReadComparisonSelection(sheetID))
                return baseline
            }
            #expect(session.comparisonReport?.id == sheetID && session.paneComparisonReport == nil)
        }
    }

    @Test(arguments: [false, true])
    func unavailablePaneComparisonDoesNotReserveThePicker(_ focused: Bool) async throws {
        try await withOriginal { _, _, session, documentID in
            let offered = try #require(session.markdownPreviewRevision)
            try #require(session.canOfferPaneOriginalComparison(for: offered))
            if focused { session.toggleZenMode() } else { session.toggleSidePane(.preview) }
            try #require(session.workspacePaneLayout(width: 900).previewWidth == nil)
            let drafts = session.tabs.recoveryDrafts
            #expect(!session.canOfferPaneOriginalComparison(for: offered))
            session.requestOriginalComparison(fromPane: offered)
            #expect(session.comparisonRequestID == nil)
            #expect(!session.isBusy && session.canEditSource)
            #expect(session.tabs.selectedID == documentID && session.tabs.recoveryDrafts == drafts)

            // Hiding the pane does not remove the independent menu action.
            session.requestOriginalComparison()
            #expect(session.comparisonRequestID != nil)
        }
    }

    @Test(arguments: [false, true])
    func paneComparisonCannotRetargetAnActionToAnotherCopyOrRevision(_ edit: Bool) async throws {
        try await withOriginal { url, baseline, session, documentID in
            let offered = try #require(session.markdownPreviewRevision)
            if edit {
                session.applyCommittedSource("次の版", to: documentID)
            } else {
                try #require(session.tabs.openReadOnly(baseline) != nil)
                session.makeEditableCopy()
            }
            let current = try #require(session.markdownPreviewRevision)
            try #require(current != offered && session.canOfferPaneOriginalComparison(for: current))
            let drafts = session.tabs.recoveryDrafts
            #expect(!session.canOfferPaneOriginalComparison(for: offered))
            session.requestOriginalComparison(fromPane: offered)
            #expect(session.comparisonRequestID == nil && session.paneComparisonReport == nil)
            #expect(!session.isBusy && session.canEditSource)
            #expect(session.markdownPreviewRevision == current && session.tabs.recoveryDrafts == drafts)
            #expect(try Data(contentsOf: url) == baseline.originalBytes)

            session.requestOriginalComparison(fromPane: current)
            #expect(session.comparisonRequestID != nil)
        }
    }

    @Test func manualPreviewDoesNotCaptureWhileThePaneShowsAComparison() async throws {
        try await withOriginal { _, baseline, session, _ in
            let offered = try #require(session.markdownPreviewRevision)
            session.requestOriginalComparison(fromPane: offered)
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { _ in baseline }
            try #require(session.paneComparisonReport?.id == id)
            try #require(!session.isBusy && session.markdownPreviewRevision == offered)
            let drafts = session.tabs.recoveryDrafts
            var preview = WorkspaceMarkdownPaneState()

            preview.refresh(for: offered, in: session)
            #expect(preview.snapshot == nil)
            #expect(session.paneComparisonReport?.id == id && session.markdownPreview == nil)

            session.dismissPaneComparison(id)
            preview.refresh(for: offered, in: session)
            let snapshot = try #require(preview.currentSnapshot(in: session))
            #expect(snapshot.source.utf8.elementsEqual(baseline.source.utf8))
            #expect(session.tabs.recoveryDrafts == drafts && session.canEditSource)
        }
    }

    @Test func cancelledPaneComparisonDoesNotPublishToEitherSurface() async throws {
        try await withOriginal { _, baseline, session, _ in
            session.requestOriginalComparison(fromPane: try #require(session.markdownPreviewRevision))
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { _ in
                session.cancelOriginalComparison(id)
                #expect(session.isFinishingCancelledComparison)
                return baseline
            }
            #expect(session.paneComparisonReport == nil && session.comparisonReport == nil)
            #expect(!session.isBusy && session.canEditSource)
        }
    }

    @Test func lineDiffUsesTheChosenSnapshotsWithoutChangingTheDraftOrOriginal() async throws {
        try await withOriginal { url, baseline, session, documentID in
            let draft = "編集版\r"
            session.applyCommittedSource(draft, to: documentID)
            let diskBytes = Data("ディスク版\n".utf8)
            try diskBytes.write(to: url)
            let recoveryBefore = session.tabs.recoveryDrafts
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { _ in try await SelectedTextFile.read(from: url) }
            let report = try #require(session.comparisonReport)
            let pairs: [(ComparisonLineDiffPair, String, String)] = [
                (.baselineToDisk, baseline.source, "ディスク版\n"),
                (.baselineToDraft, baseline.source, draft),
                (.diskToDraft, "ディスク版\n", draft),
            ]
            for (pair, before, after) in pairs {
                let sources = pair.sources(in: report.comparison)
                let result = try await LineDiff.compare(before: sources.before, after: sources.after)
                guard case .rows(let rows) = result else {
                    Issue.record("Different captured versions should yield line rows.")
                    continue
                }
                let restoredBefore = rows.filter { $0.beforeLine != nil }.map { $0.text + suffix($0.ending) }.joined()
                let restoredAfter = rows.filter { $0.afterLine != nil }.map { $0.text + suffix($0.ending) }.joined()
                #expect(Data(restoredBefore.utf8) == Data(before.utf8))
                #expect(Data(restoredAfter.utf8) == Data(after.utf8))
            }
            #expect(try Data(contentsOf: url) == diskBytes)
            #expect(session.tabs.recoveryDrafts == recoveryBefore)
            #expect(session.tabs.selectedID == documentID)
        }
    }

    @Test(arguments: [false, true])
    func encodingOnlyChangeKeepsTheByteMismatchEvenWhenLineBodiesMatch(_ utf16: Bool) async throws {
        try await withOriginal { url, baseline, session, _ in
            let changed = utf16
                ? Data([0xFE, 0xFF]) + (try #require(baseline.source.data(using: .utf16BigEndian)))
                : Data(baseline.source.utf8)
            try changed.write(to: url)
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(id) { requested in
                #expect(requested == nil)
                return try await SelectedTextFile.read(from: url)
            }
            let comparison = try #require(session.comparisonReport).comparison
            let sources = ComparisonLineDiffPair.baselineToDisk.sources(in: comparison)
            let result = try await LineDiff.compare(before: sources.before, after: sources.after)
            #expect(result == .identical)
            #expect(comparison.diskStatus == .modified)
            #expect(comparison.baseline.format.encoding == .utf8BOM)
            #expect(comparison.disk.format.encoding == (utf16 ? .utf16BE : .utf8))
            #expect(comparison.draftByteStatus == .compared(matchesBaseline: true, matchesDisk: false))
        }
    }

    private func suffix(_ ending: LineDiff.Row.Ending) -> String {
        switch ending {
        case .none: ""
        case .lf: "\n"
        case .crlf: "\r\n"
        case .cr: "\r"
        }
    }

    @Test func nativeCompositionBlocksARequestAndADeferredPicker() async throws {
        try await withOriginal { _, baseline, session, documentID in
            let (window, view) = try attachNativeEditor(to: session)
            defer { window.close() }
            markText(in: view)
            try #require(view.hasMarkedText() && !session.tabs.isComposing)
            #expect(session.canOfferOriginalComparison)
            #expect(!session.canCompareOriginal)
            session.requestOriginalComparison(fromPane: try #require(session.markdownPreviewRevision))
            try #require(session.comparisonRequestID == nil)

            view.unmarkText()
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            markText(in: view)
            await session.readOriginalComparison(id) { _ in
                Issue.record("A deferred picker must not run while the editor is composing.")
                return baseline
            }
            #expect(!session.isBusy)
            #expect(session.comparisonReport == nil)
            #expect(session.tabs.selectedID == documentID)
            #expect(view.hasMarkedText())
        }
    }

    enum NativeCompositionStart: CaseIterable {
        case afterSelection, whileReading, whileComparing
    }

    @Test(arguments: NativeCompositionStart.allCases)
    func nativeCompositionKeepsTheDraftAndRequiresAnotherComparison(_ start: NativeCompositionStart) async throws {
        try await withOriginal { url, _, session, documentID in
            let (window, view) = try attachNativeEditor(to: session)
            defer { window.close() }
            session.applyCommittedSource("手元の確定原稿", to: documentID)
            let drafts = session.tabs.recoveryDrafts
            let external = Data("外部の変更\r\n".utf8)
            try external.write(to: url)
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)

            var ranges: [NSRange] = []
            var compared = false
            @MainActor func beginComposition() {
                markText(in: view)
                #expect(view.hasMarkedText() && !session.tabs.isComposing)
                ranges = [view.selectedRange(), view.markedRange()]
            }
            await session.readOriginalComparison(id, using: { _ in
                if start == .afterSelection { beginComposition() }
                let canRead = session.canReadComparisonSelection(id)
                #expect(canRead == (start != .afterSelection))
                guard canRead else { throw CancellationError() }
                let disk = try await SelectedTextFile.read(from: url)
                if start == .whileReading { beginComposition() }
                return disk
            }, compare: { baseline, disk, draft in
                compared = true
                if start == .whileComparing { beginComposition() }
                return OriginalFileComparison(baseline: baseline, disk: disk, draftSource: draft)
            })
            #expect(compared == (start == .whileComparing))
            try #require(session.comparisonReport == nil)
            #expect(!session.isBusy)
            #expect(session.fileNotice?.contains("変換") == true)
            #expect(session.tabs.selectedID == documentID)
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(window.firstResponder === view)
            #expect([view.selectedRange(), view.markedRange()] == ranges)
            #expect(try Data(contentsOf: url) == external)

            view.unmarkText()
            let report = try await captureComparison(in: session, from: url)
            #expect(report.id != id)
            #expect(report.comparison.disk.originalBytes == external)
        }
    }

    @Test func nativeCompositionPreventsOpeningTheCapturedDiskVersionWithoutConsumingIt() async throws {
        try await withOriginal { url, _, session, _ in
            let (window, view) = try attachNativeEditor(to: session)
            defer { window.close() }
            try Data("外部の変更\r\n".utf8).write(to: url)
            let report = try await captureComparison(in: session, from: url)
            try #require(report.comparison.diskStatus == .modified)
            markText(in: view)
            try #require(view.hasMarkedText() && !session.tabs.isComposing)

            expectOpenRejected(in: session, requestedID: report.id, retainedReportID: report.id)
            #expect(view.hasMarkedText())
            view.unmarkText()
            try #require(session.openComparedDisk(report.id) != nil)
            #expect(session.tabs.selectedTab?.isReadOnly == true)
            #expect(session.comparisonReport == nil)
        }
    }

    private func attachNativeEditor(to session: WorkspaceSession) throws -> (NSWindow, NSTextView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = view
        try #require(window.makeFirstResponder(view))
        session.window = window
        return (window, view)
    }

    private func markText(in view: NSTextView) {
        view.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func rejectsCancelledOrStaleResultsAndDoesNotIssueAnotherRead() async throws {
        try await withOriginal { _, baseline, session, documentID in
            session.tabs.setComposing(true, in: documentID)
            session.requestOriginalComparison()
            #expect(session.comparisonRequestID == nil)
            session.tabs.setComposing(false, in: documentID)

            session.requestOriginalComparison()
            let cancelled = try #require(session.comparisonRequestID)
            session.cancelOriginalComparison(cancelled)
            session.requestOriginalComparison()
            let active = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(cancelled) { _ in
                Issue.record("A cancelled request must not read the file.")
                return baseline
            }
            #expect(session.comparisonRequestID == active)
            await session.readOriginalComparison(active) { _ in
                // Simulate a late callback from the native editor despite the UI edit gate.
                session.applyCommittedSource("さらに編集", to: documentID)
                return baseline
            }
            #expect(session.comparisonReport == nil)
            #expect(!session.isBusy)
            #expect(session.tabs.selectedTab?.document.source == "さらに編集")
            #expect(session.fileNotice != nil)
        }
    }

    @Test func cancellingAnInFlightReadDoesNotOverlapOrPublishALateComparison() async throws {
        let domain = "dev.hazakura.compare-cancel-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(.english)
        try await withOriginal(appearanceStore: store) { _, baseline, session, _ in
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            store.saveMenuLanguage(.kana)
            #expect(ScratchWorkspaceView(session: session).banner == "Comparing with the original…")
            let began = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            defer { began.continuation.finish(); release.continuation.finish() }
            let reading = Task {
                await session.readOriginalComparison(id) { _ in
                    began.continuation.finish()
                    for await _ in release.stream {}
                    return baseline
                }
            }
            for await _ in began.stream {}
            await session.readOriginalComparison(id) { _ in
                Issue.record("Only one reader can own the selection.")
                return baseline
            }
            session.cancelOriginalComparison(id)
            #expect(session.isBusy)
            #expect(session.originalComparisonLanguage(for: id) == nil)
            #expect(ScratchWorkspaceView(session: session).banner == "Comparison canceled. Waiting for the operation to finish…")
            session.requestOriginalComparison()
            #expect(session.comparisonRequestID == nil)
            release.continuation.finish()
            await reading.value
            #expect(session.comparisonReport == nil)
            #expect(session.fileNotice == nil)
            #expect(!session.isBusy)

            session.requestOriginalComparison()
            let nextID = try #require(session.comparisonRequestID)
            #expect(session.originalComparisonLanguage(for: nextID) == .kana)
            await session.readOriginalComparison(nextID) { _ in baseline }
            session.dismissOriginalComparison(id)
            #expect(session.comparisonReport?.id == nextID)
            session.dismissOriginalComparison(nextID)
            #expect(session.canEditSource)
        }
    }

    enum ChangeDuringComparison: CaseIterable {
        case cancelRequest, cancelTask, edit, compose
    }

    @Test(arguments: ChangeDuringComparison.allCases)
    func revalidatesBeforePublishingAComputedComparison(_ change: ChangeDuringComparison) async throws {
        try await withOriginal { _, baseline, session, documentID in
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            let began = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            defer { began.continuation.finish(); release.continuation.finish() }
            let operation = Task {
                await session.readOriginalComparison(id, using: { _ in baseline }, compare: { opened, disk, draft in
                    began.continuation.finish()
                    for await _ in release.stream {}
                    return OriginalFileComparison(baseline: opened, disk: disk, draftSource: draft)
                })
                began.continuation.finish()
            }
            for await _ in began.stream {}
            #expect(session.isBusy)
            #expect(!session.isFinishingCancelledComparison)
            switch change {
            case .cancelRequest:
                session.cancelOriginalComparison(id)
                #expect(session.isBusy)
                #expect(session.isFinishingCancelledComparison)
                #expect(!session.canEditSource)
                session.requestOriginalComparison()
                #expect(session.comparisonRequestID == nil)
            case .cancelTask: operation.cancel()
            case .edit: session.applyCommittedSource("比較中に確定した文", to: documentID)
            case .compose: session.tabs.setComposing(true, in: documentID)
            }
            release.continuation.finish()
            await operation.value

            #expect(session.comparisonReport == nil)
            #expect(session.comparisonRequestID == nil)
            #expect(!session.isBusy)
            #expect(!session.isFinishingCancelledComparison)
            #expect((session.fileNotice != nil) == (change == .edit || change == .compose))
            if change == .compose { #expect(session.tabs.isComposing) }
            if change == .edit { #expect(session.tabs.selectedTab?.document.source == "比較中に確定した文") }
        }
    }

    @Test func comparisonFailureAndPickerCancelDoNotShowAnUnchangedResult() async throws {
        try await withOriginal { _, _, session, documentID in
            session.applyCommittedSource("手元の編集", to: documentID)
            session.requestOriginalComparison()
            let cancelled = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(cancelled) { _ in nil }
            #expect(!session.isBusy)
            #expect(session.comparisonReport == nil)
            #expect(session.fileNotice == nil)
            session.requestOriginalComparison()
            let failed = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(failed) { _ in throw SelectedTextFile.ReadError.changedWhileReading }
            #expect(!session.isBusy)
            #expect(session.comparisonReport == nil)
            #expect(session.fileNotice != nil)
            #expect(session.tabs.selectedTab?.document.source == "手元の編集")
        }
    }

    @Test(arguments: [false, true])
    func comparisonFailureKeepsTheRequestLanguageInTheBanner(_ composing: Bool) async throws {
        let domain = "dev.hazakura.compare-failure-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(.kana)
        try await withOriginal(appearanceStore: store) { url, baseline, session, documentID in
            let draft = "手元の編集👩‍💻\r\n"
            session.applyCommittedSource(draft, to: documentID)
            let recovery = session.tabs.recoveryDrafts
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            store.saveMenuLanguage(.english)

            await session.readOriginalComparison(id) { _ in
                if composing { session.tabs.setComposing(true, in: documentID) }
                throw SelectedTextFile.ReadError.changedWhileReading
            }

            let expected = composing
                ? "へんかんをかくていするか、とりけしてから、もういちどげんぽんをくらべてください。"
                : "くらべるふぁいるをよみとれませんでした。よみこみちゅうにふぁいるがかわりました。もういちどえらんでください。"
            #expect(ScratchWorkspaceView(session: session).banner == expected)
            #expect(!session.isBusy && session.tabs.isComposing == composing)
            #expect(session.comparisonReport == nil && session.paneComparisonReport == nil)
            #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(draft.utf8) == true)
            #expect(session.tabs.recoveryDrafts == recovery)
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
        }
    }

    enum ReadFailureContext: CaseIterable {
        case unchanged, nativeComposition, newRevision, cancelled
    }

    @Test(arguments: ReadFailureContext.allCases)
    func comparisonReadFailureUsesTheCurrentDraftState(_ context: ReadFailureContext) async throws {
        try await withOriginal { url, baseline, session, documentID in
            let (window, view) = try attachNativeEditor(to: session)
            defer { window.close() }
            let originalDraft = "手元の編集"
            let newDraft = "比較中に確定した文"
            session.applyCommittedSource(originalDraft, to: documentID)
            session.requestOriginalComparison()
            let id = try #require(session.comparisonRequestID)
            var markedRange: NSRange?

            await session.readOriginalComparison(id) { _ in
                switch context {
                case .unchanged: break
                case .nativeComposition:
                    markText(in: view)
                    #expect(view.hasMarkedText() && !session.tabs.isComposing)
                    markedRange = view.markedRange()
                case .newRevision: session.applyCommittedSource(newDraft, to: documentID)
                case .cancelled: session.cancelOriginalComparison(id)
                }
                throw SelectedTextFile.ReadError.changedWhileReading
            }

            switch context {
            case .unchanged:
                #expect(session.fileNotice?.hasPrefix("比較先を読み取れませんでした。") == true)
            case .nativeComposition:
                #expect(session.fileNotice?.hasPrefix("変換を確定またはキャンセルしてから") == true)
                #expect(view.hasMarkedText() && view.markedRange() == markedRange)
                #expect(window.firstResponder === view)
            case .newRevision:
                #expect(session.fileNotice?.hasPrefix("手元の原稿が変わったため") == true)
            case .cancelled:
                #expect(session.fileNotice == nil)
            }
            let expectedDraft = context == .newRevision ? newDraft : originalDraft
            #expect(session.tabs.selectedID == documentID)
            #expect(session.tabs.selectedTab?.document.source == expectedDraft)
            #expect(session.tabs.recoveryDrafts.map(\.source) == [expectedDraft])
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(session.comparisonReport == nil)
            #expect(!session.isBusy)
        }
    }

    @Test func opensCapturedDiskOnceAsSeparateReadOnlyTabEvenAfterAnotherDiskEdit() async throws {
        try await withOriginal { url, baseline, session, documentID in
            session.applyCommittedSource("手元の編集\n", to: documentID)
            let capturedSource = "外部変更\r\n次の行\r最後の行\n"
            let capturedBytes = Data([0xFE, 0xFF]) + (try #require(capturedSource.data(using: .utf16BigEndian)))
            try capturedBytes.write(to: url, options: []) // Keep the file identity; only change its bytes.
            while session.tabs.tabs.count < ScratchTabs.limit - 1 {
                let added = session.tabs.newTab()
                try #require(added != nil)
            }
            let selectedDraft = session.tabs.select(documentID)
            try #require(selectedDraft)
            let oldTabs = session.tabs.tabs
            let oldDraft = try #require(session.tabs.selectedTab)
            let recoveryBefore = session.tabs.recoveryDrafts
            let report = try await captureComparison(in: session, from: url)
            try #require(report.comparison.diskStatus == .modified)
            #expect(report.comparison.disk.identity == baseline.identity)
            #expect(report.comparison.disk.originalBytes == capturedBytes)

            let latestBytes = Data("比較後の外部変更\n".utf8)
            try latestBytes.write(to: url, options: [])
            #expect(session.canOpenComparedDisk(report.id))
            #expect(session.comparisonReport?.id == report.id)
            let openedID = try #require(session.openComparedDisk(report.id))

            #expect(session.comparisonReport == nil)
            #expect(session.isBusy == false)
            #expect(session.tabs.selectedID == openedID)
            #expect(session.tabs.tabs.count == ScratchTabs.limit)
            #expect(session.tabs.tabs.filter { $0.id != openedID }.map(\.id) == oldTabs.map(\.id))
            let opened = try #require(session.tabs.selectedTab)
            let openedSnapshot = try #require(opened.selectedFile)
            #expect(opened.isReadOnly)
            #expect(WorkspaceSession.title(for: opened) == "比較時：\(baseline.name)")
            #expect(opened.copyOrigin == nil)
            #expect(opened.document.source == capturedSource)
            #expect(openedSnapshot.originalBytes == capturedBytes)
            #expect(openedSnapshot.format.encoding == .utf16BE)
            #expect(openedSnapshot.format.lineEndings == .mixed)
            #expect(openedSnapshot.version == report.comparison.disk.version)
            #expect(try Data(contentsOf: url) == latestBytes)

            for old in oldTabs {
                let kept = try #require(session.tabs.tabs.first { $0.id == old.id })
                #expect(kept.document.source == old.document.source)
                #expect(kept.document.revision == old.document.revision)
                #expect(kept.selectedFile?.version == old.selectedFile?.version)
                #expect(kept.selectedFile?.originalBytes == old.selectedFile?.originalBytes)
            }
            let draft = try #require(session.tabs.tabs.first { $0.id == oldDraft.id })
            let keptBaseline = try #require(draft.copyOrigin?.baseline)
            #expect(draft.isReadOnly == false)
            #expect(keptBaseline.version == baseline.version)
            #expect(keptBaseline.originalBytes == baseline.originalBytes)
            #expect(keptBaseline.format.encoding == .utf8BOM)
            #expect(session.tabs.recoveryDrafts == recoveryBefore)

            // Remove the read-only reference and return to the draft so neither capacity nor
            // selection would prevent a replay if the report had not really been consumed.
            let closedReference = session.tabs.requestCloseSelected()
            try #require(closedReference == .closed)
            let reselected = session.tabs.select(documentID)
            try #require(reselected)
            expectOpenRejected(in: session, requestedID: report.id, retainedReportID: nil)
        }
    }

    @Test(arguments: [OriginalFileComparison.DiskStatus.unchanged, .differentIdentity])
    func rejectsUnchangedAndUnrelatedDiskSnapshots(_ status: OriginalFileComparison.DiskStatus) async throws {
        try await withOriginal { url, _, session, _ in
            var comparisonURL = url
            if status == .differentIdentity {
                comparisonURL = url.deletingLastPathComponent().appending(path: "unrelated.md")
                try Data("別ファイルです\n".utf8).write(to: comparisonURL)
            }
            let report = try await captureComparison(in: session, from: comparisonURL)
            try #require(report.comparison.diskStatus == status)
            expectOpenRejected(in: session, requestedID: report.id, retainedReportID: report.id)
        }
    }

    enum OpenRejection: CaseIterable, Sendable {
        case staleID, editedRevision, otherSelection, composing, full
    }

    @Test(arguments: OpenRejection.allCases)
    func rejectsAnInapplicableModifiedReport(_ rejection: OpenRejection) async throws {
        try await withOriginal { url, _, session, documentID in
            let secondDraft: UUID?
            if rejection == .otherSelection {
                let readOnlyTab = session.tabs.tabs.first(where: \.isReadOnly)
                let original = try #require(readOnlyTab)
                let selectedOriginal = session.tabs.select(original.id)
                try #require(selectedOriginal)
                let copy = session.tabs.makeEditableCopyOfSelection()
                let created: UUID = try #require(copy)
                secondDraft = created
                let reselected = session.tabs.select(documentID)
                try #require(reselected)
            } else {
                secondDraft = nil
            }
            try Data("同じファイルの変更版\n".utf8).write(to: url, options: [])
            var priorReportID: UUID? = nil
            if rejection == .staleID {
                let previous = try await captureComparison(in: session, from: url)
                priorReportID = previous.id
                session.dismissOriginalComparison(previous.id)
            }
            let report = try await captureComparison(in: session, from: url)
            try #require(report.comparison.diskStatus == .modified)

            switch rejection {
            case .staleID:
                try #require(priorReportID != report.id)
            case .editedRevision:
                // The exact same text at a later revision must not revalidate the report.
                session.applyCommittedSource("比較の後に編集", to: documentID)
                session.applyCommittedSource(report.comparison.draftSource, to: documentID)
            case .otherSelection:
                // An independent copy can share the baseline, text, and revision, but not the document ID.
                let otherID = try #require(secondDraft)
                let selectedOther = session.tabs.select(otherID)
                try #require(selectedOther)
            case .composing:
                session.tabs.setComposing(true, in: documentID)
                try #require(session.tabs.isComposing)
            case .full:
                while session.tabs.tabs.count < ScratchTabs.limit {
                    let added = session.tabs.newTab()
                    try #require(added != nil)
                }
                let reselected = session.tabs.select(documentID)
                try #require(reselected)
            }
            let requestedID: UUID
            if rejection == .staleID {
                requestedID = try #require(priorReportID)
            } else {
                requestedID = report.id
            }
            expectOpenRejected(in: session, requestedID: requestedID, retainedReportID: report.id)
        }
    }

    @Test func inlineOriginalComparisonKeepsVersionReadingAvailableWhenLineDiffExceedsBudget() async throws {
        let sharedTail = String(repeating: "a\n", count: 6_001)
        let baselineSource = "基準版の先頭行\n" + sharedTail
        let diskSource = "ディスク版の先頭行\n" + sharedTail
        let draftSource = "編集版の先頭行\n" + sharedTail

        let resolvedTemp = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolvedTemp)
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-compare-budget-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "large.md")
        try Data(baselineSource.utf8).write(to: url)
        let baseline = try await SelectedTextFile.read(from: url)

        let session = WorkspaceSession(source: "")
        session.tabs.openReadOnly(baseline)
        session.makeEditableCopy()
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(draftSource, to: documentID)

        try Data(diskSource.utf8).write(to: url, options: [])
        let report = try await captureComparison(in: session, from: url)

        let diffResult = try await LineDiff.compare(before: report.comparison.baseline.source,
                                                    after: report.comparison.disk.source)
        #expect(diffResult == .exceedsBudget)
        #expect(InlineDiffWorkspaceView.allowsReadingVersions(for: .original(report)))

        // Each version remains inspectable via bounded source preview even when diff exceeds budget.
        let baselinePreview = BoundedTextPreview(source: report.comparison.baseline.source, byteLimit: 16 * 1024)
        let diskPreview = BoundedTextPreview(source: report.comparison.disk.source, byteLimit: 16 * 1024)
        let draftPreview = BoundedTextPreview(source: report.comparison.draftSource, byteLimit: 16 * 1024)
        #expect(baselinePreview.text.hasPrefix("基準版の先頭行\n"))
        #expect(diskPreview.text.hasPrefix("ディスク版の先頭行\n"))
        #expect(draftPreview.text.hasPrefix("編集版の先頭行\n"))
    }

    private func captureComparison(in session: WorkspaceSession, from url: URL) async throws -> WorkspaceSession.ComparisonReport {
        session.requestOriginalComparison()
        let id = try #require(session.comparisonRequestID)
        await session.readOriginalComparison(id) { _ in try await SelectedTextFile.read(from: url) }
        let report = try #require(session.comparisonReport)
        try #require(report.id == id)
        return report
    }

    private func expectOpenRejected(in session: WorkspaceSession, requestedID: UUID, retainedReportID: UUID?) {
        let tabIDs = session.tabs.tabs.map(\.id)
        let selectedID = session.tabs.selectedID
        let recoveryBefore = session.tabs.recoveryDrafts
        #expect(session.canOpenComparedDisk(requestedID) == false)
        #expect(session.comparisonReport?.id == retainedReportID)
        #expect(session.openComparedDisk(requestedID) == nil)
        #expect(session.comparisonReport?.id == retainedReportID)
        #expect(session.tabs.tabs.map(\.id) == tabIDs)
        #expect(session.tabs.selectedID == selectedID)
        #expect(session.tabs.recoveryDrafts == recoveryBefore)
    }

    private func withOriginal(
        legacy: SelectedTextFile.LegacyJapaneseEncoding? = nil,
        appearanceStore: AppearancePreferenceStore? = nil,
        _ body: (URL, SelectedTextFile, WorkspaceSession, UUID) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(root)
        defer { free(canonical) }
        let directory = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-compare-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "original.md")
        let baseline: SelectedTextFile
        if let legacy {
            let bytes = Data(legacy == .shiftJIS ? [0x93, 0xFA, 0x0D, 0x0A] : [0xC6, 0xFC, 0x0D, 0x0A])
            try bytes.write(to: url)
            baseline = try await SelectedTextFile.read(from: url, legacyEncoding: legacy)
        } else {
            try Data("\u{FEFF}開いた時点\r\n".utf8).write(to: url)
            baseline = try await SelectedTextFile.read(from: url)
        }
        let session = WorkspaceSession(source: "サンプル", appearanceStore: appearanceStore)
        session.requestOriginalComparison()
        #expect(session.comparisonRequestID == nil)
        session.tabs.openReadOnly(baseline)
        session.makeEditableCopy()
        let id = try #require(session.tabs.selectedID)
        session.workspacePreviewLayoutChanged(width: 900)
        try await body(url, baseline, session, id)
    }
}
