import AppKit
@testable import HazakuraNext
import Testing

@MainActor
struct WorkspacePreviewPaneTests {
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

    @Test func paneCoalescesRepeatedRefreshAndReleasesAnOutdatedSnapshot() throws {
        let session = WorkspaceSession(source: "# 初版")
        let id = try #require(session.tabs.selectedID)
        var preview = WorkspaceMarkdownPaneState()
        #expect(preview.outdatedSnapshotID(in: session) == nil)

        preview.refresh(in: session)
        let first = try #require(preview.currentSnapshot(in: session))
        preview.refresh(in: session)
        #expect(preview.snapshot?.id == first.id)

        session.applyCommittedSource("# 次の版", to: id)
        #expect(preview.currentSnapshot(in: session) == nil)
        #expect(preview.outdatedSnapshotID(in: session) == first.id)
        preview.removeOutdatedSnapshot(in: session)
        #expect(preview.snapshot == nil)
        #expect(preview.outdatedSnapshotID(in: session) == nil)
        #expect(preview.needsRefresh)
        preview.refresh(in: session)
        #expect(preview.currentSnapshot(in: session)?.source == "# 次の版")
        #expect(preview.needsRefresh == false)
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

    @Test func paneCaptureRefusesUnannouncedNativeComposition() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = NSTextView(frame: frame)
        window.contentView = editor
        try #require(window.makeFirstResponder(editor))
        let session = WorkspaceSession(source: "原稿")
        session.window = window
        editor.setMarkedText("変換", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText() && !session.tabs.isComposing)

        #expect(session.captureMarkdownPreview() == nil)
        #expect(session.canToggleSidePane == false)
        session.toggleSidePane(.preview)
        #expect(session.showsSidePane(.preview))
        #expect(session.resizeSidePane(.preview, to: 220, workspaceWidth: 900) == false)
        #expect(editor.hasMarkedText())
        #expect(session.markdownPreview == nil)
        editor.unmarkText()
        #expect(session.captureMarkdownPreview()?.source == "原稿")
        #expect(session.canToggleSidePane)
    }
}
