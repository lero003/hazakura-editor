import AppKit
@testable import HazakuraNext
import Testing

@MainActor
struct SourceNavigationNativeBoundaryTests {
    @Test func viewMenuOffersDirectHeadingNavigationWithoutOpeningReader() throws {
        let delegate = ScratchApplicationDelegate(source: "# 合成原稿")
        let menu = try #require(delegate.makeMainMenu().item(withTitle: "表示")?.submenu)
        let headings = try #require(menu.item(withTitle: "原文の見出しへ移動…"))
        #expect(headings.target === delegate && headings.action != nil)
        #expect(menu.item(withTitle: "原文の行へ移動…")?.keyEquivalent == "l")
    }

    @Test func sourceNavigationWaitsForAnAttachedSheetToEnd() throws {
        let session = WorkspaceSession(source: "一行目\r\n桜の原稿")
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { window.close(); sheet.close() }
        session.window = window
        window.simulatedSheet = sheet
        try #require(!session.isBusy && window.attachedSheet === sheet)
        #expect(!session.canRequestLineJump && !session.canRequestSourceSearch && !session.canRequestHeadingJump)
        session.requestHeadingJump()
        #expect(session.headingJumpRequest == nil)
        session.requestLineJump()
        #expect(session.lineJumpRequest == nil)
        if let id = session.lineJumpRequest?.id { session.dismissLineJump(id) }
        session.requestSourceSearch()
        #expect(session.sourceSearchRequest == nil)
        if let id = session.sourceSearchRequest?.id { session.dismissSourceSearch(id) }

        window.simulatedSheet = nil
        #expect(session.canRequestLineJump && session.canRequestSourceSearch)
        #expect(session.readySourceRevealID == nil)
    }

    @Test func headingJumpUsesVerifiedLocationsAndNeverAnEarlierRequest() async throws {
        let source = "# 窓辺 🌸\r\n\r\n```md\r\n# not a heading\r\n```\r\n\r\n## 窓辺 🌸\r\n\r\n結び\r\n----\r\n"
        let session = WorkspaceSession(source: "")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let revision = session.tabs.selectedTab?.document.revision
        let drafts = session.tabs.recoveryDrafts
        session.requestHeadingJump()
        let request = try #require(session.headingJumpRequest)
        #expect(session.isBusy && !session.canEditSource && session.markdownPreview == nil)
        #expect(!session.confirmHeadingJump(request.id, headingID: 0))
        guard case .available(let headings) = try #require(await session.loadSourceHeadings(request.id)) else {
            Issue.record("Expected verified source headings")
            return
        }
        #expect(headings.map(\.line) == [1, 7, 9])
        #expect(headings.map(\.level) == [1, 2, 2])
        #expect(headings.map(\.title) == ["窓辺 🌸", "窓辺 🌸", "結び"])
        let heading = try #require(headings.dropFirst().first)
        #expect(!session.confirmHeadingJump(request.id, headingID: heading.id + 1))
        try #require(session.confirmHeadingJump(request.id, headingID: heading.id))
        #expect(session.sourceRevealNeedsFocus(request.id, documentID: documentID))
        let expected = (source as NSString).range(of: "## 窓辺 🌸").location
        #expect(session.takeSourceReveal(request.id, documentID: documentID, editorSource: source) == NSRange(location: expected, length: 0))
        #expect(session.tabs.selectedTab?.document.revision == revision && session.tabs.recoveryDrafts == drafts)
        session.requestHeadingJump()
        let newRequest = try #require(session.headingJumpRequest)
        #expect(!session.confirmHeadingJump(request.id, headingID: heading.id))
        #expect(!session.confirmHeadingJump(newRequest.id, headingID: heading.id))
        session.applyCommittedSource("追記\n" + source, to: documentID)
        #expect(session.headingJumpRequest == nil && session.readySourceRevealID == nil)
        #expect(await session.loadSourceHeadings(newRequest.id) == nil)
    }

    @Test func headingJumpLeavesLineNavigationAvailableForLargeDrafts() async throws {
        let source = "# 合成原稿\n" + String(repeating: "paragraph\n\n", count: 12_000)
        let session = WorkspaceSession(source: source)
        session.requestHeadingJump()
        let id = try #require(session.headingJumpRequest?.id)
        guard case .unavailable(.inputTooLarge) = try #require(await session.loadSourceHeadings(id)) else {
            Issue.record("Expected the preview parser’s byte limit")
            return
        }
        #expect(!session.confirmHeadingJump(id, headingID: 0))
        session.dismissHeadingJump(id)
        #expect(session.canRequestLineJump && session.readySourceRevealID == nil)
    }

    enum Navigation: CaseIterable, Sendable { case lineJump, headingJump, sourceSearch }

    @Test(arguments: Navigation.allCases)
    func sourceNavigationDoesNotQueueARevealWhileNativeTextIsMarked(_ navigation: Navigation) async throws {
        let prefix = "一行目 🌸\r\n"
        let source = prefix + "# 桜の原稿"
        let session = WorkspaceSession(source: "原稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let drafts = session.tabs.recoveryDrafts
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = NSTextView(frame: frame)
        editor.string = source
        window.contentView = editor
        try #require(window.makeFirstResponder(editor))
        session.window = window

        let requestID: UUID
        let range: NSRange
        let confirm: () -> Bool
        switch navigation {
        case .lineJump:
            session.requestLineJump()
            let id = try #require(session.lineJumpRequest?.id)
            requestID = id
            range = NSRange(location: prefix.utf16.count, length: 0)
            confirm = { session.confirmLineJump(id, line: 2) }
        case .headingJump:
            session.requestHeadingJump()
            let id = try #require(session.headingJumpRequest?.id)
            guard case .available(let headings) = try #require(await session.loadSourceHeadings(id)) else {
                Issue.record("Expected a verified heading")
                return
            }
            let heading = try #require(headings.first)
            requestID = id
            range = NSRange(location: prefix.utf16.count, length: 0)
            confirm = { session.confirmHeadingJump(id, headingID: heading.id) }
        case .sourceSearch:
            session.requestSourceSearch()
            let id = try #require(session.sourceSearchRequest?.id)
            let report = try #require(await session.searchSource(id, query: "桜"))
            let match = try #require(report.results.matches.first)
            requestID = id
            range = match.range
            confirm = { session.selectSourceSearchMatch(id, reportID: report.id, matchID: match.id) }
        }

        editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText() && !session.tabs.isComposing)
        let selection = editor.selectedRange()
        let marked = editor.markedRange()
        #expect(!confirm())
        #expect(session.readySourceRevealID == nil)
        #expect((session.lineJumpRequest?.id ?? session.headingJumpRequest?.id ?? session.sourceSearchRequest?.id) == requestID)
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange() == selection && editor.markedRange() == marked)
        #expect(session.tabs.recoveryDrafts == drafts)

        editor.unmarkText()
        editor.string = source // Simulate cancelling the candidate without changing the model.
        try #require(confirm())
        #expect(session.takeSourceReveal(requestID, documentID: documentID, editorSource: editor.string) == range)
        #expect(session.readySourceRevealID == nil)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    private final class SheetStateWindow: NSWindow {
        var simulatedSheet: NSWindow?
        override var attachedSheet: NSWindow? { simulatedSheet }
    }
}
