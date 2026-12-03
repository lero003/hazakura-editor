import AppKit
@testable import HazakuraNext
import HazakuraNextEditor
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

    enum SourceSearchField: CaseIterable, Sendable { case query, replacement }

    @Test(arguments: SourceSearchField.allCases)
    func sourceSearchCancellationWaitsForTheActiveSheetField(_ field: SourceSearchField) throws {
        _ = NSApplication.shared
        let source = "一行目\r\n桜の原稿"
        let session = WorkspaceSession(source: "初稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let drafts = session.tabs.recoveryDrafts

        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let host = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { host.simulatedSheet = nil; sheet.close(); host.close() }
        session.window = host
        session.requestSourceSearch()
        let staleID = try #require(session.sourceSearchRequest?.id)
        session.dismissSourceSearch(staleID)
        session.requestSourceSearch()
        let id = try #require(session.sourceSearchRequest?.id)
        try #require(id != staleID)

        let form = NSView(frame: frame)
        let query = NSTextView(frame: NSRect(x: 0, y: 100, width: 300, height: 100))
        let replacement = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        form.addSubview(query)
        form.addSubview(replacement)
        sheet.contentView = form
        let fieldEditor = field == .query ? query : replacement
        try #require(sheet.makeFirstResponder(fieldEditor) && sheet.firstResponder === fieldEditor)
        host.simulatedSheet = sheet
        fieldEditor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(fieldEditor.hasMarkedText() && session.hasNativeMarkedText == false && session.tabs.isComposing == false)
        let marked = fieldEditor.markedRange()
        let selection = fieldEditor.selectedRange()
        session.cancelSourceSearch(id)
        try #require(session.sourceSearchRequest?.id == id)
        #expect(sheet.firstResponder === fieldEditor && fieldEditor.hasMarkedText())
        #expect(fieldEditor.markedRange() == marked && fieldEditor.selectedRange() == selection)

        fieldEditor.unmarkText()
        try #require(fieldEditor.hasMarkedText() == false)
        session.cancelSourceSearch(staleID)
        try #require(session.sourceSearchRequest?.id == id)
        session.cancelSourceSearch(id)
        #expect(session.sourceSearchRequest == nil)
        host.simulatedSheet = nil
        #expect(session.readySourceRevealID == nil)
        #expect(session.tabs.selectedID == documentID && session.tabs.selectedTab?.document.source == source)
        #expect(session.tabs.recoveryDrafts == drafts)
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

    enum HeadingSelection: CaseIterable, Sendable { case afterSecond, beforeFirst, differentSource }

    @Test(arguments: HeadingSelection.allCases)
    func headingJumpPreselectsFromTheNativeEditorWithoutMovingIt(_ scenario: HeadingSelection) async throws {
        _ = NSApplication.shared
        let throughSecond = "前書き 🌸\r\n\r\n# 第一章\r\n\r\n本文 🌙\r\n\r\n## 第二章\r\n\r\n続きの本文。"
        let throughThird = throughSecond + "\r\n\r\n# 第三章\r\n\r\n"
        let source = throughThird + "結び"
        let nativeSource = scenario == .differentSource ? throughThird + "付記" : source
        let session = WorkspaceSession(source: "初稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let revision = try #require(session.tabs.selectedTab?.document.revision)
        let drafts = session.tabs.recoveryDrafts
        try #require(drafts.isEmpty == false)

        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = TextKitEditor.makeScrollView(initialText: nativeSource, documentID: documentID, coordinator: nil)
        let editor = try #require(scroll.documentView as? NSTextView)
        window.contentView = scroll
        session.window = window
        try #require(window.makeFirstResponder(editor))
        let selection = NSRange(location: scenario == .beforeFirst ? 0 : throughSecond.utf16.count, length: 0)
        editor.setSelectedRange(selection)
        try #require(editor.selectedRange() == selection)

        func expectUnchanged() {
            #expect(editor.selectedRange() == selection)
            #expect(editor.string.utf8.elementsEqual(nativeSource.utf8))
            #expect(session.tabs.selectedID == documentID)
            #expect(session.tabs.selectedTab?.document.revision == revision)
            #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
            #expect(session.tabs.recoveryDrafts == drafts)
            #expect(session.readySourceRevealID == nil)
        }

        session.requestHeadingJump()
        let id = try #require(session.headingJumpRequest?.id)
        guard case .available(let headings) = try #require(await session.loadSourceHeadings(id)) else {
            Issue.record("Expected verified source headings")
            return
        }
        try #require(headings.map(\.title) == ["第一章", "第二章", "第三章"])
        let expectedHeading = headings[scenario == .afterSecond ? 1 : 0]
        #expect(session.initialSourceHeadingID(id) == expectedHeading.id)
        expectUnchanged()

        session.dismissHeadingJump(id)
        #expect(session.headingJumpRequest == nil)
        #expect(session.initialSourceHeadingID(id) == nil)
        expectUnchanged()
    }

    enum HeadingJumpAction: CaseIterable, Sendable { case confirm, cancel }

    @Test(arguments: HeadingJumpAction.allCases)
    func headingJumpWaitsForSheetInputAndRequestsEditorFocusOnlyOnConfirmation(_ action: HeadingJumpAction) async throws {
        let prefix = "前書き 🌸\r\n\r\n"
        let source = prefix + "## 桜のしおり"
        let session = WorkspaceSession(source: "初稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let revision = session.tabs.selectedTab?.document.revision
        let drafts = session.tabs.recoveryDrafts
        try #require(drafts.isEmpty == false)

        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let host = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { host.simulatedSheet = nil; sheet.close(); host.close() }
        session.window = host
        session.requestHeadingJump()
        let id = try #require(session.headingJumpRequest?.id)
        host.simulatedSheet = sheet
        guard case .available(let headings) = try #require(await session.loadSourceHeadings(id)) else {
            Issue.record("Expected a verified heading")
            return
        }
        let heading = try #require(headings.first)

        let fieldEditor = NSTextView(frame: frame)
        sheet.contentView = fieldEditor
        try #require(sheet.makeFirstResponder(fieldEditor))
        fieldEditor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(fieldEditor.hasMarkedText() && session.hasNativeMarkedText == false && session.tabs.isComposing == false)
        let marked = fieldEditor.markedRange()
        try #require(session.confirmHeadingJump(id, headingID: heading.id) == false)
        #expect(session.headingJumpRequest?.id == id && session.readySourceRevealID == nil)
        #expect(sheet.firstResponder === fieldEditor && fieldEditor.markedRange() == marked)

        fieldEditor.unmarkText()
        switch action {
        case .confirm:
            try #require(session.confirmHeadingJump(id, headingID: heading.id))
            host.simulatedSheet = nil
            #expect(session.sourceRevealNeedsFocus(id, documentID: documentID))
            #expect(session.takeSourceReveal(id, documentID: documentID, editorSource: source) ==
                    NSRange(location: prefix.utf16.count, length: 0))
        case .cancel:
            session.dismissHeadingJump(id)
            host.simulatedSheet = nil
            #expect(session.sourceRevealNeedsFocus(id, documentID: documentID) == false)
        }
        #expect(session.headingJumpRequest == nil && session.readySourceRevealID == nil)
        #expect(session.tabs.selectedID == documentID && session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.selectedTab?.document.source == source && session.tabs.recoveryDrafts == drafts)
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

    enum Reader: CaseIterable, Sendable { case single, bookCurrentTab, bookOtherTab }

    @Test(arguments: Reader.allCases)
    func readerReturnWaitsForSheetInputAndRequestsEditorFocus(_ reader: Reader) throws {
        let prefix = "前書き 🌸\r\n\r\n"
        let source = prefix + "## 桜のしおり"
        let session = WorkspaceSession(source: "# 合成原稿")
        let target = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: target)
        if reader != .single { session.newTab() }
        if reader == .bookCurrentTab { session.selectTab(target) }
        let selectedBeforeReturn = session.tabs.selectedID
        let drafts = session.tabs.recoveryDrafts
        try #require(!drafts.isEmpty)
        let range = NSRange(location: prefix.utf16.count, length: 0)
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let host = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { host.simulatedSheet = nil; sheet.close(); host.close() }
        session.window = host

        let requestID: UUID
        let reveal: @MainActor () -> Bool
        if reader == .single {
            session.requestMarkdownPreview()
            let id = try #require(session.markdownPreview?.id)
            requestID = id
            reveal = { session.requestMarkdownReveal(id, offset: range.location) }
        } else {
            session.requestBookPreview()
            let id = try #require(session.bookPreviewRequest?.id)
            try #require(session.confirmBookPreview(id, orderedTabIDs: session.tabs.tabs.map(\.id)) != nil)
            requestID = id
            reveal = { session.requestBookReveal(id, chapterID: target, offset: range.location) }
        }

        let fieldEditor = NSTextView(frame: frame)
        sheet.contentView = fieldEditor
        try #require(sheet.makeFirstResponder(fieldEditor))
        host.simulatedSheet = sheet
        fieldEditor.setMarkedText("変換中", selectedRange: NSRange(location: 3, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(fieldEditor.hasMarkedText())
        let marked = fieldEditor.markedRange()
        try #require(!reveal())
        #expect((session.markdownPreview?.id ?? session.bookPreviewRequest?.id) == requestID)
        #expect(session.tabs.selectedID == selectedBeforeReturn)
        #expect(sheet.firstResponder === fieldEditor && fieldEditor.markedRange() == marked)
        #expect(session.readySourceRevealID == nil && session.tabs.recoveryDrafts == drafts)

        fieldEditor.unmarkText()
        try #require(reveal())
        if reader == .single {
            #expect(session.readySourceRevealID == nil)
            session.dismissMarkdownPreview(requestID)
        }
        host.simulatedSheet = nil
        #expect(session.tabs.selectedID == target)
        #expect(session.sourceRevealNeedsFocus(requestID, documentID: target))
        #expect(session.takeSourceReveal(requestID, documentID: target, editorSource: source) == range)
        #expect(session.readySourceRevealID == nil)
        #expect(session.tabs.selectedTab?.document.source == source && session.tabs.recoveryDrafts == drafts)
    }

    @Test func lineJumpAcceptsFullWidthDigits() {
        #expect(SourceLineJumpView.lineNumber(from: "２") == 2)
    }

    @Test(arguments: [
        ("1", 1), ("1234567890", 1_234_567_890), ("１２３４５６７８９０", 1_234_567_890),
        ("９8７6５4３2１0", 9_876_543_210), ("０00000000１", 1),
    ])
    func lineJumpParsesUpToTenHalfWidthFullWidthOrMixedDigits(_ input: String, expected: Int) {
        #expect(SourceLineJumpView.lineNumber(from: input) == expected)
    }

    @Test(arguments: [
        "", "0", "０", "0０", "00000000001", "００００００００００１", "０000000000１",
        " 2", "２ ", "１ 2", "\t2", "２\r\n", "１\n2", "２\u{3000}",
        "+2", "-2", "＋２", "－２", "１,2", "２．０", "#２",
        "٢", "²", "②", "𝟚", "2️⃣", "二",
    ])
    func lineJumpRejectsInvalidNumbers(_ input: String) {
        #expect(SourceLineJumpView.lineNumber(from: input) == nil)
    }

    @Test func fullWidthLineJumpRevealsTheUTF16LineStartWithoutChangingTheDraft() throws {
        let prefix = "一行目 🌸\r\n\r\n"
        let source = prefix + "三行目 ０か\u{3099}"
        let session = WorkspaceSession(source: "初稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let revision = try #require(session.tabs.selectedTab?.document.revision)
        let drafts = session.tabs.recoveryDrafts
        try #require(drafts.isEmpty == false)

        let line = try #require(SourceLineJumpView.lineNumber(from: "３"))
        session.requestLineJump()
        let id = try #require(session.lineJumpRequest?.id)
        try #require(session.confirmLineJump(id, line: line))
        #expect(session.sourceRevealNeedsFocus(id, documentID: documentID))
        #expect(session.takeSourceReveal(id, documentID: documentID, editorSource: source) ==
                NSRange(location: prefix.utf16.count, length: 0))
        #expect(session.tabs.selectedID == documentID)
        #expect(session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    enum LineJumpAction: CaseIterable, Sendable { case confirm, cancel }

    @Test(arguments: LineJumpAction.allCases)
    func lineJumpWaitsForTheFieldEditorAndRequestsFocusOnlyOnConfirmation(_ action: LineJumpAction) throws {
        let prefix = "一行目 🌸\r\n"
        let source = prefix + "第二行"
        let session = WorkspaceSession(source: "初稿")
        let documentID = try #require(session.tabs.selectedID)
        session.applyCommittedSource(source, to: documentID)
        let revision = try #require(session.tabs.selectedTab?.document.revision)
        let drafts = session.tabs.recoveryDrafts
        try #require(drafts.isEmpty == false)
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let host = SheetStateWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { host.simulatedSheet = nil; sheet.close(); host.close() }
        session.window = host
        session.requestLineJump()
        let request = try #require(session.lineJumpRequest)

        let fieldEditor = NSTextView(frame: frame)
        sheet.contentView = fieldEditor
        try #require(sheet.makeFirstResponder(fieldEditor) && sheet.firstResponder === fieldEditor)
        host.simulatedSheet = sheet
        fieldEditor.setMarkedText("２", selectedRange: NSRange(location: 1, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(fieldEditor.hasMarkedText() && session.hasNativeMarkedText == false && session.tabs.isComposing == false)
        let marked = fieldEditor.markedRange()
        let selection = fieldEditor.selectedRange()
        switch action {
        case .confirm:
            try #require(session.confirmLineJump(request.id, line: 2) == false)
        case .cancel:
            session.cancelLineJump(request.id)
        }
        try #require(session.lineJumpRequest?.id == request.id)
        #expect(session.readySourceRevealID == nil)
        #expect(sheet.firstResponder === fieldEditor && fieldEditor.hasMarkedText())
        #expect(fieldEditor.markedRange() == marked && fieldEditor.selectedRange() == selection)
        #expect(session.tabs.recoveryDrafts == drafts)

        fieldEditor.unmarkText()
        try #require(fieldEditor.hasMarkedText() == false)
        switch action {
        case .confirm:
            #expect(session.confirmLineJump(request.id, line: 3) == false)
            try #require(session.confirmLineJump(request.id, line: 2))
            host.simulatedSheet = nil
            #expect(session.sourceRevealNeedsFocus(request.id, documentID: documentID))
            #expect(session.takeSourceReveal(request.id, documentID: documentID, editorSource: source) ==
                    NSRange(location: prefix.utf16.count, length: 0))
        case .cancel:
            session.cancelLineJump(request.id)
            host.simulatedSheet = nil
            #expect(session.sourceRevealNeedsFocus(request.id, documentID: documentID) == false)
        }
        #expect(session.lineJumpRequest == nil && session.readySourceRevealID == nil)
        #expect(session.tabs.selectedID == documentID && session.tabs.selectedTab?.document.revision == revision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)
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
