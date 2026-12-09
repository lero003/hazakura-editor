import AppKit
import Darwin
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspacePreviewPaneTests {
    @Test func tableColumnMeasurementsFollowCellEditsAndFontChanges() async throws {
        func table(_ body: String) async throws -> MarkdownPreview.Table? {
            let source = "| 見出し | 数 |\n| --- | --- |\n| " + body + " | 2 |"
            guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
                return nil
            }
            return blocks.first?.table
        }
        let short = try #require(await table("小"))
        let longer = try #require(await table("長い文章を含む欄"))
        let measurement = MarkdownTableColumnMeasurement()
        let original = measurement.widths(for: short, points: 14)
        let edited = measurement.widths(for: longer, points: 14)
        #expect(edited[0] > original[0])
        #expect(edited[1] == original[1])
        #expect(measurement.widths(for: longer, points: 20)[0] > edited[0])
        #expect(measurement.widths(for: short, points: 14) == original)
    }

    @Test func tableLayoutFitsTypicalProseTablesWithoutClippingAndScrollsWideTables() async throws {
        let proseSource = """
        | 年代 | 区分 | 主な変化の説明 |
        | --- | --- | --- |
        | 2026年 | 普及期 | 個人向けの小型モデルと日常機器が結び付き、文章作成の支援が広がる。 |
        | 2046年 | 制度期 | 権限管理と記録の照合が整備され、利用者が安全に知識を扱えるようになる。 |
        """
        guard case .rendered(let proseBlocks) = try await MarkdownPreview.renderForWorkspacePreview(proseSource),
              let proseTable = proseBlocks.first?.table else {
            Issue.record("Expected prose table")
            return
        }
        let measurement = MarkdownTableColumnMeasurement()
        let prosePreferred = measurement.widths(for: proseTable, points: 12.5)
        let proseLayout = MarkdownTableColumnLayout.resolve(preferredWidths: prosePreferred, points: 12.5, viewport: 440)
        #expect(!proseLayout.overflowsViewport)
        #expect(abs(proseLayout.totalWidth - 440) < 0.5)
        #expect(proseLayout.widths[2] > proseLayout.widths[0])

        let narrowLayout = MarkdownTableColumnLayout.resolve(preferredWidths: [48, 52], points: 12.5, viewport: 440)
        #expect(!narrowLayout.overflowsViewport)
        #expect(abs(narrowLayout.totalWidth - 440) < 0.5)

        let widePreferred = Array(repeating: CGFloat(130), count: 7)
        let wideLayout = MarkdownTableColumnLayout.resolve(preferredWidths: widePreferred, points: 12.5, viewport: 440)
        #expect(wideLayout.overflowsViewport)
        #expect(wideLayout.totalWidth > 440)
        #expect(wideLayout.widths.allSatisfy { $0 >= 120 })
    }

    @Test func widePreviewCanUseAvailableScreenSpace() throws {
        let session = WorkspaceSession(source: "")
        #expect(session.resizeSidePane(.preview, to: 850, workspaceWidth: 1600))
        let layout = session.workspacePaneLayout(width: 1600)
        #expect(layout.previewWidth == 850)
        #expect(layout.editorWidth >= 360)
    }

    @Test func layoutPrioritizesTheEditorWhenNarrowOrFocused() {
        let wide = WorkspacePaneLayout(width: 900, isFocused: false)
        #expect(wide.sidebarWidth != nil && wide.previewWidth != nil)
        #expect(900 - (wide.sidebarWidth ?? 0) - (wide.previewWidth ?? 0) > 400)

        let narrow = WorkspacePaneLayout(width: 700, isFocused: false)
        #expect(narrow.sidebarWidth != nil && narrow.previewWidth == nil)
        let compact = WorkspacePaneLayout(width: 450, isFocused: false)
        #expect(compact.sidebarWidth == nil && compact.previewWidth == nil)
        let focused = WorkspacePaneLayout(width: 1_200, isFocused: true)
        #expect(focused.sidebarWidth == nil && focused.previewWidth == nil)
    }

    @Test(arguments: [false, true])
    func previewCapacityDoesNotDependOnTheVisibilityPreference(showsPreview: Bool) {
        let narrow = WorkspacePaneLayout(width: 750, isFocused: false, showsPreview: showsPreview)
        #expect(narrow.canShowPreview == false)
        #expect(narrow.previewWidth == nil)

        let wide = WorkspacePaneLayout(width: 900, isFocused: false, showsPreview: showsPreview)
        #expect(wide.canShowPreview)
        #expect((wide.previewWidth != nil) == showsPreview)

        let narrowWithoutDocuments = WorkspacePaneLayout(width: 750, isFocused: false,
                                                         showsDocuments: false, showsPreview: showsPreview)
        #expect(narrowWithoutDocuments.canShowPreview)
        #expect((narrowWithoutDocuments.previewWidth != nil) == showsPreview)

        let focused = WorkspacePaneLayout(width: 1_200, isFocused: true, showsPreview: showsPreview)
        #expect(focused.canShowPreview == false)
        #expect(focused.previewWidth == nil)
    }

    @Test func thePreviewCanUseAnIntermediateWidthWhenTheDocumentsPaneIsClosed() throws {
        let session = WorkspaceSession(source: "初稿")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定した原稿", to: id)
        let draft = session.tabs.recoveryDraft(for: id)
        let width: CGFloat = 700
        #expect(session.workspacePaneLayout(width: width).previewWidth == nil)

        session.toggleSidePane(.documents)
        let layout = session.workspacePaneLayout(width: width)
        #expect(layout.sidebarWidth == nil)
        try #require(layout.previewWidth != nil)
        #expect(session.resizeSidePane(.preview, to: 9_000, workspaceWidth: width))
        let resized = session.workspacePaneLayout(width: width)
        let previewWidth = try #require(resized.previewWidth)
        #expect(previewWidth == 332)
        #expect(resized.editorWidth == 360)
        #expect(resized.editorWidth + previewWidth + WorkspacePaneLayout.dividerWidth == width)

        #expect(session.workspacePaneLayout(width: 639).previewWidth == nil)
        #expect(session.workspacePaneLayout(width: 640).previewWidth != nil)
        #expect(session.workspacePaneLayout(width: width).previewWidth == previewWidth)
        session.toggleZenMode()
        #expect(session.workspacePaneLayout(width: width).previewWidth == nil)
        session.toggleZenMode()
        #expect(session.workspacePaneLayout(width: width).previewWidth == previewWidth)
        session.toggleSidePane(.documents)
        let belowThreePaneMinimum = session.workspacePaneLayout(width: 799)
        #expect(belowThreePaneMinimum.sidebarWidth != nil)
        #expect(belowThreePaneMinimum.previewWidth == nil)
        let atThreePaneMinimum = session.workspacePaneLayout(width: 800)
        #expect(atThreePaneMinimum.sidebarWidth != nil && atThreePaneMinimum.previewWidth != nil)
        #expect(session.tabs.selectedID == id && session.tabs.recoveryDraft(for: id) == draft)
        #expect(session.tabs.selectedTab?.document.source == "確定した原稿")
    }

    @Test func paneResizeProtectsTheEditorAndRestoresThePreferenceAfterNarrowing() throws {
        let session = WorkspaceSession(source: "原稿")
        let initial = session.workspacePaneLayout(width: 900)
        let right = try #require(initial.previewWidth)
        #expect(session.resizeSidePane(.documents, to: 9_000, workspaceWidth: 900))
        let adjusted = session.workspacePaneLayout(width: 900)
        #expect(adjusted.previewWidth == right)
        #expect(adjusted.editorWidth >= 360)
        #expect(adjusted.sidebarWidth != initial.sidebarWidth)

        let squeezed = session.workspacePaneLayout(width: 800)
        let squeezedWidth = try #require(squeezed.sidebarWidth)
        let adjustedWidth = try #require(adjusted.sidebarWidth)
        #expect(squeezedWidth < adjustedWidth)
        #expect(squeezed.editorWidth >= 360)
        #expect(session.workspacePaneLayout(width: 700).previewWidth == nil)
        #expect(session.workspacePaneLayout(width: 900).sidebarWidth == adjusted.sidebarWidth)
        session.toggleSidePane(.documents)
        #expect(session.resizeSidePane(.documents, to: 145, workspaceWidth: 900) == false)
        session.toggleSidePane(.documents)
        #expect(session.workspacePaneLayout(width: 900).sidebarWidth == adjusted.sidebarWidth)
    }

    @Test(arguments: [450, 640, 799, 800, 900, 1_200, 1_600])
    func maximumRequestedWidthsStillLeaveRoomForTheEditor(windowWidth: Int) {
        let session = WorkspaceSession(source: "原稿")
        let width = CGFloat(windowWidth)
        session.resizeSidePane(.documents, to: 9_000, workspaceWidth: width)
        session.resizeSidePane(.preview, to: 9_000, workspaceWidth: width)
        let layout = session.workspacePaneLayout(width: width)
        let dividerCount = [layout.sidebarWidth, layout.previewWidth].compactMap { $0 }.count
        let total = layout.editorWidth + (layout.sidebarWidth ?? 0) + (layout.previewWidth ?? 0)
            + CGFloat(dividerCount) * WorkspacePaneLayout.dividerWidth
        #expect(total == width)
        #expect(layout.editorWidth >= 360)
    }

    @Test func paneResizeClampsAndDoesNotMutateWhileComposing() throws {
        let session = WorkspaceSession(source: "原稿")
        let id = try #require(session.tabs.selectedID)
        #expect(session.resizeSidePane(.preview, to: 0, workspaceWidth: 900))
        let width = session.workspacePaneLayout(width: 900).previewWidth
        #expect(width == 220)
        #expect(session.resizeSidePane(.preview, to: .infinity, workspaceWidth: 900) == false)
        session.tabs.setComposing(true, in: id)
        #expect(session.resizeSidePane(.preview, to: 300, workspaceWidth: 900) == false)
        #expect(session.workspacePaneLayout(width: 900).previewWidth == width)
        #expect(session.tabs.isComposing)
    }

    @Test func eitherPaneCanBeHiddenWithoutChangingTheDocumentOrTheOtherPane() throws {
        let session = WorkspaceSession(source: "初稿")
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定した原稿", to: id)
        let draft = session.tabs.recoveryDraft(for: id)
        let preview = try #require(session.captureMarkdownPreview())

        session.toggleSidePane(.documents)
        #expect(session.workspacePaneLayout(width: 900).sidebarWidth == nil)
        #expect(session.workspacePaneLayout(width: 900).previewWidth != nil)
        session.toggleSidePane(.preview)
        #expect(session.workspacePaneLayout(width: 900).previewWidth == nil)
        #expect(session.workspacePaneLayout(width: 900).sidebarWidth == nil)

        session.toggleZenMode()
        #expect(session.canToggleSidePane == false)
        session.toggleSidePane(.preview)
        session.toggleZenMode()
        #expect(session.showsSidePane(.preview) == false)
        session.toggleSidePane(.preview)
        #expect(session.workspacePaneLayout(width: 450).previewWidth == nil)
        #expect(session.workspacePaneLayout(width: 900).previewWidth != nil)
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.recoveryDraft(for: id) == draft)
        #expect(session.isMarkdownPreviewCurrent(preview) && session.canEditSource)
    }

    @Test func paneTogglesDoNotChangePendingInputOrAnActiveSheetRequest() throws {
        let session = WorkspaceSession(source: "原稿")
        let id = try #require(session.tabs.selectedID)
        session.tabs.setComposing(true, in: id)
        #expect(session.canToggleSidePane == false)
        session.toggleSidePane(.documents)
        #expect(session.showsSidePane(.documents) && session.tabs.isComposing)
        session.tabs.setComposing(false, in: id)

        session.requestMarkdownPreview()
        let sheet = try #require(session.markdownPreview)
        #expect(session.canToggleSidePane == false)
        session.toggleSidePane(.preview)
        #expect(session.showsSidePane(.preview) && session.markdownPreview?.id == sheet.id)
        #expect(session.resizeSidePane(.preview, to: 220, workspaceWidth: 900) == false)
        session.dismissMarkdownPreview(sheet.id)
        #expect(session.canToggleSidePane)
        #expect(session.showsSidePane(.preview))
    }

    @Test func paneActionsWaitForTheFirstLayoutReport() throws {
        let session = WorkspaceSession(source: "# 確定済み")
        #expect(session.markdownPreviewRevision == nil)

        session.workspacePreviewLayoutChanged(width: 900)
        let revision = try #require(session.markdownPreviewRevision)
        session.requestMarkdownPreview(fromPane: revision)
        #expect(session.markdownPreview?.source == "# 確定済み")
    }

    @Test func paneOpensTheExistingReaderWithTheCommittedRevisionAndReadingPosition() throws {
        let session = sessionWithVisiblePreview(source: "初稿")
        let document = try #require(session.tabs.selectedID)
        let source = "# か\u{3099}\r\n\r\n本文"
        session.applyCommittedSource(source, to: document)
        let revision = try #require(session.markdownPreviewRevision)
        let drafts = session.tabs.recoveryDrafts

        // A position recorded through the menu must also be used by the pane.
        session.requestMarkdownPreview()
        let fromMenu = try #require(session.markdownPreview)
        session.rememberMarkdownReadingPosition(1, previewID: fromMenu.id)
        session.dismissMarkdownPreview(fromMenu.id)

        session.requestMarkdownPreview(fromPane: revision)
        let fromPane = try #require(session.markdownPreview)
        #expect(fromPane.id != fromMenu.id)
        #expect(fromPane.documentID == document && fromPane.revision == revision.revision)
        #expect(fromPane.source.utf8.elementsEqual(source.utf8))
        #expect(fromPane.readingResume == .sameRevision(1))
        session.requestMarkdownPreview(fromPane: revision)
        #expect(session.markdownPreview?.id == fromPane.id)
        #expect(session.tabs.recoveryDrafts == drafts)
        session.dismissMarkdownPreview(fromPane.id)
        #expect(session.tabs.selectedID == document && session.canEditSource)
    }

    @Test func paneReaderStartsAtTheCurrentVisibleBlockOrKeepsTheRememberedPosition() async throws {
        let session = sessionWithVisiblePreview(source: "# 旧版")
        let staleRevision = try #require(session.markdownPreviewRevision)
        let source = "# 開始\r\n\r\n最初の段落\r\n\r\n## 後半\r\n\r\n最後の段落 か\u{3099}"
        session.applyCommittedSource(source, to: staleRevision.documentID)
        let stalePane = try #require(session.markdownPreviewRevision)
        let drafts = session.tabs.recoveryDrafts

        session.requestMarkdownPreview()
        let remembered = try #require(session.markdownPreview)
        session.rememberMarkdownReadingPosition(1, previewID: remembered.id)
        session.dismissMarkdownPreview(remembered.id)
        session.workspacePreviewLayoutChanged(width: nil)
        session.workspacePreviewLayoutChanged(width: 900)
        let current = try #require(session.markdownPreviewRevision)
        try #require(current != stalePane && stalePane != staleRevision)

        guard case .rendered(let blocks) = try await MarkdownPreview.renderForReader(source) else {
            Issue.record("The committed source should produce a Reader projection.")
            return
        }
        let late = try #require(blocks.indices.last)
        try #require(late > 1)
        session.requestMarkdownPreview(fromPane: current, position: .init(revision: current, blockIndex: late))
        let fromPane = try #require(session.markdownPreview)
        #expect(fromPane.documentID == current.documentID && fromPane.revision == current.revision)
        #expect(fromPane.source.utf8.elementsEqual(source.utf8))
        #expect(fromPane.readingResume.resolve(in: blocks) == .block(late))
        session.dismissMarkdownPreview(fromPane.id)

        let rejected: [WorkspaceSession.MarkdownPaneReadingPosition] = [
            .init(revision: staleRevision, blockIndex: late),
            .init(revision: stalePane, blockIndex: late),
            .init(revision: current, blockIndex: -1),
        ]
        for hint in rejected {
            session.requestMarkdownPreview(fromPane: current, position: hint)
            let fallback = try #require(session.markdownPreview)
            #expect(fallback.readingResume.resolve(in: blocks) == .block(1))
            session.dismissMarkdownPreview(fallback.id)
        }
        #expect(session.tabs.selectedID == current.documentID)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    enum PaneReaderChange: CaseIterable { case revision, tab, paneHidden, focused, composing }

    @Test(arguments: PaneReaderChange.allCases)
    func paneReaderRejectsAnOutdatedAction(_ change: PaneReaderChange) throws {
        let session = sessionWithVisiblePreview(source: "初稿")
        let expected = try #require(session.markdownPreviewRevision)
        switch change {
        case .revision: session.applyCommittedSource("次の版", to: expected.documentID)
        case .tab: session.newTab()
        case .paneHidden: session.toggleSidePane(.preview)
        case .focused: session.toggleZenMode()
        case .composing: session.tabs.setComposing(true, in: expected.documentID)
        }
        session.requestMarkdownPreview(fromPane: expected)
        #expect(session.markdownPreview == nil)
    }

    @Test(arguments: [false, true])
    func manualRefreshDoesNotCaptureWhenItsPaneWasClosed(_ focused: Bool) throws {
        let session = sessionWithVisiblePreview(source: "# 初版")
        let offered = try #require(session.markdownPreviewRevision)
        var preview = WorkspaceMarkdownPaneState()
        if focused { session.toggleZenMode() } else { session.toggleSidePane(.preview) }
        try #require(session.workspacePaneLayout(width: 900).previewWidth == nil)
        preview.refresh(for: offered, in: session)
        #expect(preview.snapshot == nil)
        #expect(session.markdownPreview == nil && !session.isBusy)
    }

    @Test(arguments: [false, true])
    func manualRefreshDoesNotRetargetAnOldAction(_ edit: Bool) throws {
        let session = sessionWithVisiblePreview(source: "# 初版")
        let offered = try #require(session.markdownPreviewRevision)
        var preview = WorkspaceMarkdownPaneState()
        if edit { session.applyCommittedSource("# 次の版", to: offered.documentID) }
        else { session.newTab() }
        let current = try #require(session.markdownPreviewRevision)
        try #require(current != offered)
        let drafts = session.tabs.recoveryDrafts

        preview.refresh(for: offered, in: session)
        #expect(preview.snapshot == nil)
        #expect(!preview.needsRefresh)
        #expect(session.markdownPreview == nil && !session.isBusy && session.canEditSource)
        #expect(session.markdownPreviewRevision == current && session.tabs.recoveryDrafts == drafts)

        preview.refresh(for: current, in: session)
        let snapshot = try #require(preview.currentSnapshot(in: session))
        #expect(snapshot.documentID == current.documentID && snapshot.revision == current.revision)
    }

    @Test func paneCoalescesRepeatedRefreshAndReleasesAnOutdatedSnapshot() throws {
        let session = sessionWithVisiblePreview(source: "# 初版")
        let offered = try #require(session.markdownPreviewRevision)
        var preview = WorkspaceMarkdownPaneState()
        #expect(preview.outdatedSnapshotID(in: session) == nil)

        preview.refresh(for: offered, in: session)
        let first = try #require(preview.currentSnapshot(in: session))
        preview.refresh(for: offered, in: session)
        #expect(preview.snapshot?.id == first.id)

        session.applyCommittedSource("# 次の版", to: offered.documentID)
        #expect(preview.currentSnapshot(in: session) == nil)
        #expect(preview.outdatedSnapshotID(in: session) == first.id)
        preview.removeOutdatedSnapshot(in: session)
        #expect(preview.snapshot == nil)
        #expect(preview.outdatedSnapshotID(in: session) == nil)
        #expect(preview.needsRefresh)
        preview.refresh(for: offered, in: session)
        #expect(preview.snapshot == nil && preview.needsRefresh)
        preview.refresh(for: try #require(session.markdownPreviewRevision), in: session)
        #expect(preview.currentSnapshot(in: session)?.source == "# 次の版")
        #expect(preview.needsRefresh == false)
    }

    @Test func paneLanguageChangesKeepTheManualSnapshotAndAcceptTheInFlightLiveResult() async throws {
        let domain = "dev.hazakura.pane-language-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        let session = WorkspaceSession(source: "# か\u{3099}\r\n本文", appearanceStore: store)
        session.workspacePreviewLayoutChanged(width: 900)
        let revision = try #require(session.markdownPreviewRevision)
        var pane = WorkspaceMarkdownPaneState()
        pane.refresh(for: revision, in: session)
        let original = try #require(pane.currentSnapshot(in: session))

        #expect(session.markdownPaneTitle(for: revision, language: session.savedMenuLanguage) == "原稿 1")
        store.saveMenuLanguage(.english)
        #expect(session.markdownPaneTitle(for: revision, language: session.savedMenuLanguage) == "Manuscript 1")
        store.saveMenuLanguage(.kana)
        #expect(session.markdownPaneTitle(for: revision, language: session.savedMenuLanguage) == "げんこう 1")
        let stillCurrent = try #require(pane.currentSnapshot(in: session))
        #expect(stillCurrent.id == original.id)
        #expect(stillCurrent.source.utf8.elementsEqual(original.source.utf8))

        let live = await WorkspaceLiveMarkdownPreview.load(for: revision, in: session, wait: {}, render: { source in
            #expect(source.utf8.elementsEqual(original.source.utf8))
            store.saveMenuLanguage(.english)
            return try await MarkdownPreview.render(source)
        })
        let expected = try await MarkdownPreview.render(original.source)
        #expect(live?.result == expected)
        #expect(session.markdownPaneTitle(for: revision, language: session.savedMenuLanguage) == "Manuscript 1")

        session.workspacePreviewLayoutChanged(width: 799)
        session.workspacePreviewLayoutChanged(width: 900)
        #expect(session.markdownPaneTitle(for: revision, language: session.savedMenuLanguage) == nil)
        #expect(pane.currentSnapshot(in: session) == nil)
    }

    @Test func livePreviewKeepsItsPaneIdentityButProjectsTheExactCommittedRevision() async throws {
        let session = sessionWithVisiblePreview(source: "# 初版\r\n\r\n最初の本文")
        let initial = try #require(session.markdownPreviewRevision)
        let initialPane = WorkspaceLiveMarkdownPreview.presentationID(for: initial)
        let original = try #require(await WorkspaceLiveMarkdownPreview.load(for: initial, in: session, wait: {}, render: {
            try await MarkdownPreview.renderForWorkspacePreview($0)
        }))
        #expect(original.revision == initial)

        session.applyCommittedSource("# 次の版\r\n\r\n編集後の本文 か\u{3099}", to: initial.documentID)
        let edited = try #require(session.markdownPreviewRevision)
        try #require(edited != initial)
        #expect(WorkspaceLiveMarkdownPreview.presentationID(for: edited) == initialPane)
        #expect(original.revision != edited)
        session.requestMarkdownPreview(fromPane: original.revision)
        #expect(session.markdownPreview == nil)
        let current = try #require(await WorkspaceLiveMarkdownPreview.load(for: edited, in: session, wait: {}, render: {
            try await MarkdownPreview.renderForWorkspacePreview($0)
        }))
        #expect(current.revision == edited)
        #expect(current.result != original.result)

        session.newTab()
        let otherTab = try #require(session.markdownPreviewRevision)
        let otherPane = WorkspaceLiveMarkdownPreview.presentationID(for: otherTab)
        #expect(otherPane != initialPane)
        session.workspacePreviewLayoutChanged(width: nil)
        #expect(session.markdownPreviewRevision == nil)
        session.workspacePreviewLayoutChanged(width: 900)
        let reopened = try #require(session.markdownPreviewRevision)
        #expect(reopened.documentID == otherTab.documentID && reopened.revision == otherTab.revision)
        #expect(WorkspaceLiveMarkdownPreview.presentationID(for: reopened) != otherPane)
    }

    @Test func livePreviewSkipsOldRevisionsBeforeRenderingAndUsesTheLatestCommittedSource() async throws {
        let session = sessionWithVisiblePreview(source: "# 初版")
        let document = try #require(session.tabs.selectedID)
        let first = try #require(session.markdownPreviewRevision)
        let skipped = await WorkspaceLiveMarkdownPreview.load(for: first, in: session, wait: {
            session.applyCommittedSource("# 次の版", to: document)
        }, render: { _ in
            Issue.record("A superseded revision must not reach the renderer.")
            return .rendered([])
        })
        #expect(skipped == nil)
        let latest = try #require(session.markdownPreviewRevision)
        let drafts = session.tabs.recoveryDrafts
        let output = await WorkspaceLiveMarkdownPreview.load(for: latest, in: session, wait: {}, render: { source in
            #expect(source == "# 次の版")
            return try await MarkdownPreview.render(source)
        })
        let rendered = try #require(output?.result)
        let expected = try await MarkdownPreview.render("# 次の版")
        #expect(rendered == expected)
        #expect(session.tabs.recoveryDrafts == drafts && session.markdownPreview == nil && session.canEditSource)
    }

    @Test(arguments: [true, false])
    func livePreviewDropsAResultAfterPaneHidingOrTabChange(hide: Bool) async throws {
        let session = sessionWithVisiblePreview(source: "# 初版")
        let first = try #require(session.markdownPreviewRevision)
        let output = await WorkspaceLiveMarkdownPreview.load(for: first, in: session, wait: {}, render: { _ in
            if hide { session.toggleSidePane(.preview) } else { session.newTab() }
            return .rendered([])
        })
        #expect(output == nil)
    }

    @Test func aReopenedPaneCannotReuseItsPreviousManualSnapshot() throws {
        let session = sessionWithVisiblePreview(source: "# 確定済み")
        let old = try #require(session.markdownPreviewRevision)
        var preview = WorkspaceMarkdownPaneState()
        preview.refresh(for: old, in: session)
        let original = try #require(preview.currentSnapshot(in: session))
        session.workspacePreviewLayoutChanged(width: 850)
        #expect(preview.currentSnapshot(in: session)?.id == original.id)

        session.workspacePreviewLayoutChanged(width: 799)
        session.workspacePreviewLayoutChanged(width: 850)
        #expect(preview.currentSnapshot(in: session) == nil)
        preview.removeOutdatedSnapshot(in: session)
        preview.refresh(for: old, in: session)
        #expect(preview.snapshot == nil)
        let fresh = try #require(session.markdownPreviewRevision)
        preview.refresh(for: fresh, in: session)
        #expect(preview.currentSnapshot(in: session)?.source == "# 確定済み")
    }

    @Test(arguments: [false, true], [false, true])
    func livePreviewRechecksLayoutAfterWaitingAndRendering(_ duringRender: Bool, reopened: Bool) async throws {
        let session = sessionWithVisiblePreview(source: "# 確定済み")
        let offered = try #require(session.markdownPreviewRevision)
        @MainActor func hidePane() {
            session.workspacePreviewLayoutChanged(width: 799)
            if reopened { session.workspacePreviewLayoutChanged(width: 800) }
        }
        let output = await WorkspaceLiveMarkdownPreview.load(for: offered, in: session, wait: {
            if !duringRender { hidePane() }
        }, render: { source in
            #expect(duringRender, "A pane hidden during the wait must not reach the renderer.")
            #expect(source == "# 確定済み")
            hidePane()
            return .rendered([])
        })
        #expect(output == nil)
        #expect(session.markdownPreviewRevision != offered)
        if reopened {
            let fresh = try #require(session.markdownPreviewRevision)
            #expect(fresh.documentID == offered.documentID && fresh.revision == offered.revision)
        } else {
            #expect(session.markdownPreviewRevision == nil)
        }
    }

    @Test func livePreviewCancellationBeforeRenderingLeavesNothingToShow() async throws {
        let session = sessionWithVisiblePreview(source: "# 初版")
        let revision = try #require(session.markdownPreviewRevision)
        let output = await WorkspaceLiveMarkdownPreview.load(for: revision, in: session, wait: {
            throw CancellationError()
        }, render: { _ in
            Issue.record("A cancelled delay must not reach the renderer.")
            return .rendered([])
        })
        #expect(output == nil)
    }

    @Test func livePreviewDropsAResultFromARendererThatReturnsAfterTaskCancellation() async throws {
        let session = sessionWithVisiblePreview(source: "# 初版")
        let revision = try #require(session.markdownPreviewRevision)
        let task = Task { @MainActor in
            await WorkspaceLiveMarkdownPreview.load(for: revision, in: session, wait: {}, render: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .rendered([])
            })
        }
        let output = await task.value
        #expect(task.isCancelled)
        #expect(output == nil)
    }

    @Test func paneCapturesTheSelectedRevisionWithoutStartingAModalOperation() throws {
        let source = "# か\u{3099}\r\n本文"
        let session = WorkspaceSession(source: source)
        let document = try #require(session.tabs.selectedTab?.document)
        let checkpoint = session.tabs.recoveryDrafts

        let preview = try #require(session.captureMarkdownPreview())
        #expect(preview.documentID == document.id)
        #expect(preview.revision == document.revision)
        #expect(preview.source.utf8.elementsEqual(source.utf8))
        #expect(session.isMarkdownPreviewCurrent(preview))
        #expect(session.markdownPreview == nil)
        #expect(session.canEditSource && session.canChangeTab)
        #expect(session.tabs.recoveryDrafts == checkpoint)

        session.applyCommittedSource("# 更新", to: document.id)
        #expect(session.isMarkdownPreviewCurrent(preview) == false)
        let updated = try #require(session.captureMarkdownPreview())
        #expect(updated.source == "# 更新")
        session.newTab()
        #expect(session.isMarkdownPreviewCurrent(updated) == false)
    }

    @Test(arguments: [true, false])
    func livePreviewChecksUnannouncedNativeCompositionBeforeAndAfterRendering(beforeRender: Bool) async throws {
        let session = sessionWithVisiblePreview(source: "# 確定済み")
        let (window, editor) = try attachNativeEditor(to: session)
        defer { window.close() }
        let revision = try #require(session.markdownPreviewRevision)
        let output = await WorkspaceLiveMarkdownPreview.load(for: revision, in: session, wait: {
            if beforeRender { markText(in: editor) }
        }, render: { source in
            #expect(!beforeRender)
            #expect(source == "# 確定済み")
            markText(in: editor)
            return .rendered([])
        })
        #expect(output == nil)
        #expect(editor.hasMarkedText() && !session.tabs.isComposing)
        #expect(session.tabs.selectedTab?.document.source == "# 確定済み")
    }

    @Test func paneCaptureRefusesUnannouncedNativeComposition() throws {
        let session = sessionWithVisiblePreview(source: "原稿")
        let (window, editor) = try attachNativeEditor(to: session)
        defer { window.close() }
        markText(in: editor)
        try #require(editor.hasMarkedText() && !session.tabs.isComposing)

        #expect(session.captureMarkdownPreview() == nil)
        #expect(session.canToggleSidePane == false)
        session.toggleSidePane(.preview)
        #expect(session.showsSidePane(.preview))
        #expect(session.resizeSidePane(.preview, to: 220, workspaceWidth: 900) == false)
        let revision = try #require(session.markdownPreviewRevision)
        var manualPreview = WorkspaceMarkdownPaneState()
        manualPreview.refresh(for: revision, in: session)
        #expect(manualPreview.snapshot == nil)
        session.requestMarkdownPreview(fromPane: revision)
        #expect(editor.hasMarkedText())
        #expect(session.markdownPreview == nil)
        editor.unmarkText()
        manualPreview.refresh(for: revision, in: session)
        #expect(manualPreview.currentSnapshot(in: session)?.source == "原稿")
        #expect(session.canToggleSidePane)
    }

    @Test func previewOnlyModeHidesEditorWhilePreservingSidebarAndResetsOnZen() throws {
        let session = WorkspaceSession(source: "# タイトル\n本文")
        let id = try #require(session.tabs.selectedID)
        #expect(session.workspaceDisplayMode == .split)
        #expect(session.isPreviewOnly == false)

        session.setWorkspaceDisplayMode(.previewOnly)
        #expect(session.isPreviewOnly)
        #expect(session.workspaceDisplayMode == .previewOnly)
        let previewOnly = session.workspacePaneLayout(width: 1_000)
        #expect(previewOnly.editorWidth == 0)
        #expect(previewOnly.sidebarWidth != nil)
        #expect((previewOnly.previewWidth ?? 0) > 700)

        let narrowPreviewOnly = WorkspacePaneLayout(width: 600, isFocused: false, showsDocuments: false, isPreviewOnly: true)
        #expect(narrowPreviewOnly.editorWidth == 0)
        #expect(narrowPreviewOnly.sidebarWidth == nil)
        #expect(narrowPreviewOnly.previewWidth == 600)

        session.toggleZenMode()
        #expect(session.isZenMode)
        #expect(session.isPreviewOnly == false)
        session.toggleZenMode()
        #expect(session.tabs.selectedID == id)
        #expect(session.tabs.selectedTab?.document.source == "# タイトル\n本文")
    }

    @Test func switchingDirectlyFromEditorOnlyToPreviewOnlyPublishesMarkdownPreviewRevision() throws {
        let session = WorkspaceSession(source: "# 見出し\n\n本文")
        session.setWorkspaceDisplayMode(.editorOnly)
        session.workspacePreviewLayoutChanged(width: 1000)
        #expect(session.markdownPreviewRevision == nil)

        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1000)
        #expect(session.isPreviewOnly)
        let revision = try #require(session.markdownPreviewRevision)
        let snapshot = try #require(session.captureLiveMarkdownPreview(for: revision))
        #expect(snapshot.source == "# 見出し\n\n本文")

        session.setWorkspaceDisplayMode(.editorOnly)
        #expect(session.markdownPreviewRevision == nil)
    }

    @Test func readerAllowsVerifiedExternalAndWorkspaceRelativeLinksWhileRejectingStaleOrUnsafeLinks() async throws {
        let resolvedTemp = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolvedTemp)
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-reader-link-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# 一章\n\n[次章](chapter2.md)\n".utf8).write(to: root.appending(path: "chapter1.md"))
        try Data("# 二章\n\n本文です。\n".utf8).write(to: root.appending(path: "chapter2.md"))

        let session = WorkspaceSession(source: "")
        let (window, _) = try attachNativeEditor(to: session)
        defer { window.close() }
        session.workspaceDocumentsLayoutChanged(width: 900)
        let presentationID = try #require(session.workspaceDocumentsPresentationID)
        session.requestFolderCatalog(in: .sidebar)
        let catalogID = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(catalogID, chooseSidebarRoot: {
            SelectedOpenAccess(droppedURL: root)
        }) { nil }
        let report = try #require(session.sidebarFolderCatalog)
        let entry1 = try #require(report.catalog.entries.first(where: { $0.name == "chapter1.md" }))
        try #require(session.prepareSidebarFolderEntry(reportID: report.id, presentationID: presentationID, entryID: entry1.id))
        let opening = try #require(session.folderEntryOpening)
        await session.readPreparedFolderEntry(opening.id) { _ in nil }
        let doc1ID = try #require(session.tabs.selectedID)
        try #require(session.tabs.selectedTab?.document.source.contains("chapter2.md") == true)

        var openedExternal: [URL] = []
        session.openExternalPreviewURL = { url in
            openedExternal.append(url)
            return true
        }

        session.requestMarkdownPreview()
        let reader = try #require(session.markdownPreview)
        try #require(reader.documentID == doc1ID)

        // External https link opens while Reader is active, only with the current previewID.
        let external = try #require(URL(string: "https://hazakura.dev"))
        session.openPreviewLink(external, from: doc1ID, previewID: UUID())
        #expect(openedExternal.isEmpty)
        session.openPreviewLink(external, from: doc1ID) // Missing previewID must be blocked while Reader is open.
        #expect(openedExternal.isEmpty)
        session.openPreviewLink(external, from: doc1ID, previewID: reader.id)
        #expect(openedExternal == [external])
        #expect(session.markdownPreview?.id == reader.id)

        // Unsafe scheme is rejected.
        let unsafe = try #require(URL(string: "javascript:alert(1)"))
        session.openPreviewLink(unsafe, from: doc1ID, previewID: reader.id)
        #expect(openedExternal == [external])
        #expect(session.fileNotice != nil)

        // Relative workspace Markdown link opens the target tab and dismisses the Reader.
        let relative = try #require(URL(string: "chapter2.md"))
        let task = try #require(session.openPreviewLinkTask(relative, from: doc1ID, previewID: reader.id))
        await task.value
        #expect(session.markdownPreview == nil)
        #expect(session.tabs.selectedTab?.document.source.contains("# 二章") == true)
    }

    @Test func markdownSyntaxAndSmartEditingTargetOnlyMarkdownAndUntitledTabs() {
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename(nil))
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("notes"))
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("chapter.md"))
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("README.MARKDOWN"))
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("guide.mdx"))
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("deploy.sh") == false)
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("main.swift") == false)
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("config.json") == false)
        #expect(ScratchWorkspaceView.isMarkdownSyntaxFilename("plain.txt") == false)
    }

    private func sessionWithVisiblePreview(source: String) -> WorkspaceSession {
        let session = WorkspaceSession(source: source)
        session.workspacePreviewLayoutChanged(width: 900)
        return session
    }

    private func attachNativeEditor(to session: WorkspaceSession) throws -> (NSWindow, NSTextView) {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let editor = NSTextView(frame: frame)
        window.contentView = editor
        let focused = window.makeFirstResponder(editor)
        if !focused { window.close() }
        try #require(focused)
        session.window = window
        return (window, editor)
    }

    private func markText(in editor: NSTextView) {
        editor.setMarkedText("変換", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
    }
}
