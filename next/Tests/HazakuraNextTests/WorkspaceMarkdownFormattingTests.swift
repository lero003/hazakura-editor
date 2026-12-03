import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceMarkdownFormattingTests {
    enum Style: CaseIterable, Sendable {
        case bold, italic, code

        var decoration: MarkdownSelectionDecoration {
            switch self { case .bold: .bold; case .italic: .italic; case .code: .inlineCode }
        }
        var delimiter: String {
            switch self { case .bold: "**"; case .italic: "*"; case .code: "``" }
        }
    }

    @Test(arguments: Style.allCases)
    func decorationKeepsTheExactSelectionAndOneUndoBeforeExplicitSave(_ style: Style) async throws {
        let parent = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let fixture = URL(filePath: parent, directoryHint: .isDirectory)
            .appending(path: "hazakura-bold-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { if Self.canonicalPath(fixture) == fixture.path { try? FileManager.default.removeItem(at: fixture) } }
        let file = fixture.appending(path: "原稿.md")
        let store = DraftRecoveryStore(directory: fixture.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let before = "前🌸\r\n"
        let chosen = style == .code ? "か\u{3099} `e\u{301}` 🧑🏽‍💻" : "か\u{3099} e\u{301} 🧑🏽‍💻"
        let after = "\r\n後"
        let source = before + chosen + after
        let formatted = before + style.delimiter + chosen + style.delimiter + after
        try Data(source.utf8).write(to: file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "", recovery: queue)
        let window = Self.makeWindow()
        session.window = window
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { _ in SelectedOpenAccess(url: file, needsStop: false) })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let selection = NSRange(location: before.utf16.count, length: chosen.utf16.count)
        editor.view.setSelectedRange(selection)
        try #require(session.canDecorateSelectedMarkdown)
        session.decorateSelectedMarkdown(style.decoration)
        #expect(editor.view.selectedRange() == NSRange(location: selection.location + style.delimiter.utf16.count,
                                                       length: selection.length))
        try await expectState(editor, text: formatted, queue: queue, store: store)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try await expectState(editor, text: source, queue: queue, store: store)
        #expect(!editor.undo.canUndo)
        try #require(editor.undo.canRedo)
        editor.undo.redo()
        try await expectState(editor, text: formatted, queue: queue, store: store)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: file) == Data(formatted.utf8))
        #expect(try await store.drafts().isEmpty)
    }

    enum Disallowed: CaseIterable, Sendable { case empty, spaces, multiline, existingMarker, composing, noFocus }

    @Test(arguments: Disallowed.allCases)
    func unavailableFormattingDoesNotMutateOrRegisterUndo(_ scenario: Disallowed) throws {
        let source = "一 行\r\n**既存**"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let selection: NSRange = switch scenario {
        case .empty: NSRange(location: 1, length: 0)
        case .spaces: NSRange(location: 1, length: 2)
        case .multiline: NSRange(location: 0, length: source.utf16.count)
        case .existingMarker: (source as NSString).range(of: "既存")
        case .composing, .noFocus: NSRange(location: 0, length: 1)
        }
        editor.view.setSelectedRange(selection)
        if scenario == .composing { session.tabs.setComposing(true, in: tab.id) }
        if scenario == .noFocus { _ = window.makeFirstResponder(nil) }
        if scenario == .empty || scenario == .composing || scenario == .noFocus { #expect(!session.canDecorateSelectedMarkdown) }
        session.decorateSelectedMarkdown(.bold)
        #expect(Data(editor.view.string.utf8) == Data(source.utf8))
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
        #expect(!editor.undo.canUndo)
    }

    @Test(arguments: [("- [x]", "- [ ] "), ("9) [X]", "10) [ ] ")])
    func continueTaskListInsertsAtFixedCaretWithoutWritingOriginal(marker: String, nextMarker: String) async throws {
        let parent = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let fixture = URL(filePath: parent, directoryHint: .isDirectory)
            .appending(path: "hazakura-list-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { if Self.canonicalPath(fixture) == fixture.path { try? FileManager.default.removeItem(at: fixture) } }
        let file = fixture.appending(path: "原稿.md")
        let store = DraftRecoveryStore(directory: fixture.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let before = "前\r\n\(marker) か\u{3099} 🧑🏽‍💻"
        let after = "\r\n後"
        let inserted = "\r\n" + nextMarker
        let source = before + after
        let updated = before + inserted + after
        try Data(source.utf8).write(to: file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "", recovery: queue)
        let window = Self.makeWindow()
        session.window = window
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { _ in SelectedOpenAccess(url: file, needsStop: false) })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
        try #require(session.canContinueMarkdownList)
        session.continueMarkdownList()
        #expect(editor.view.selectedRange() == NSRange(location: (before + inserted).utf16.count, length: 0))
        try await expectState(editor, text: updated, queue: queue, store: store)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try await expectState(editor, text: source, queue: queue, store: store)
        #expect(!editor.undo.canUndo)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
    }

    enum ListRefusal: CaseIterable, Sendable { case selection, nativeComposition, noFocus, middleOfItem }

    @Test(arguments: ListRefusal.allCases)
    func continueListNeverEditsUnverifiedCaret(_ refusal: ListRefusal) throws {
        let source = "- 一 花"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        switch refusal {
        case .selection:
            editor.view.setSelectedRange(NSRange(location: 2, length: 1))
        case .nativeComposition:
            editor.view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            editor.view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                                      replacementRange: NSRange(location: NSNotFound, length: 0))
            try #require(editor.view.hasMarkedText())
        case .noFocus:
            editor.view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            try #require(window.makeFirstResponder(nil))
        case .middleOfItem:
            editor.view.setSelectedRange(NSRange(location: 3, length: 0))
        }
        #expect(session.canContinueMarkdownList == (refusal == .middleOfItem))
        let before = editor.view.string
        let hadUndo = editor.undo.canUndo
        session.continueMarkdownList()
        #expect(Data(editor.view.string.utf8) == Data(before.utf8))
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
        #expect(editor.undo.canUndo == hadUndo)
        if refusal == .nativeComposition { #expect(editor.view.hasMarkedText()) }
    }

    @Test(arguments: [false, true])
    func indentOnlyTheCaretLineAsOneUndo(_ decrease: Bool) async throws {
        let parent = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let fixture = URL(filePath: parent, directoryHint: .isDirectory)
            .appending(path: "hazakura-list-indent-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { if Self.canonicalPath(fixture) == fixture.path { try? FileManager.default.removeItem(at: fixture) } }
        let store = DraftRecoveryStore(directory: fixture.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let leading = "- 前\r\n"
        let logicalCaret = "2. か\u{3099} 🧑🏽‍💻"
        let remaining = "本文\r\n- 後"
        let unindented = leading + logicalCaret + remaining
        let indented = leading + "  " + logicalCaret + remaining
        let source = decrease ? indented : unindented
        let updated = decrease ? unindented : indented
        let original = fixture.appending(path: "原稿.md")
        try Data(source.utf8).write(to: original, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "", recovery: queue)
        let window = Self.makeWindow()
        session.window = window
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { _ in SelectedOpenAccess(url: original, needsStop: false) })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let logicalOffset = (leading + logicalCaret).utf16.count
        editor.view.setSelectedRange(NSRange(location: logicalOffset + (decrease ? 2 : 0), length: 0))
        try #require(session.canContinueMarkdownList)
        session.adjustMarkdownListIndentation(decrease ? .decrease : .increase)
        #expect(editor.view.selectedRange() == NSRange(location: logicalOffset + (decrease ? 0 : 2), length: 0))
        try await expectState(editor, text: updated, queue: queue, store: store)
        #expect(try Data(contentsOf: original) == Data(source.utf8))
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try await expectState(editor, text: source, queue: queue, store: store)
        #expect(editor.undo.canUndo == false)
        #expect(try Data(contentsOf: original) == Data(source.utf8))
    }

    @Test func indentationRefusesSelectionAndNativeComposition() throws {
        let source = "- 一 花"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: 2, length: 1))
        session.adjustMarkdownListIndentation(.increase)
        #expect(editor.view.string.utf8.elementsEqual(source.utf8))
        #expect(editor.undo.canUndo == false)
        editor.view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        editor.view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.view.hasMarkedText())
        let marked = editor.view.string
        let hadUndo = editor.undo.canUndo
        session.adjustMarkdownListIndentation(.increase)
        #expect(editor.view.hasMarkedText() && editor.view.string.utf8.elementsEqual(marked.utf8))
        #expect(editor.undo.canUndo == hadUndo)
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
    }

    @Test func expandedEditCannotRetargetAMovedCaretOrAnUnrelatedLine() throws {
        let source = "- 一 花\r\n- 二 空"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: 2, length: 0))
        let target = try #require(TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id))
        let unrelated = (source as NSString).range(of: "- 二 空")
        #expect(TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: "  - 二 空",
                                                replacementRange: unrelated, stillCurrent: { true }) == false)
        let originalLine = (source as NSString).range(of: "- 一 花")
        let applied = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: "  - 一 花",
                                                       replacementRange: originalLine, stillCurrent: {
            editor.view.setSelectedRange(NSRange(location: 3, length: 0))
            return true
        })
        #expect(applied == false)
        #expect(editor.view.string.utf8.elementsEqual(source.utf8))
        #expect(editor.undo.canUndo == false)
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
    }

    private func expectState(_ editor: Editor, text: String, queue: RecoveryCheckpointQueue,
                             store: DraftRecoveryStore) async throws {
        let tab = try #require(editor.session.tabs.selectedTab)
        let draft = try #require(editor.session.tabs.recoveryDraft(for: tab.id))
        await queue.waitForCurrentWorker()
        #expect(Data(editor.view.string.utf8) == Data(text.utf8))
        #expect(Data(tab.document.source.utf8) == Data(text.utf8))
        #expect(try await store.drafts() == [draft])
    }

    private static func canonicalPath(_ url: URL) -> String? {
        guard let path = Darwin.realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    private static func makeWindow() -> KeyWindow {
        _ = NSApplication.shared
        return KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
                         backing: .buffered, defer: true)
    }

    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    @MainActor
    private struct Editor {
        let session: WorkspaceSession
        let window: KeyWindow
        let view: NSTextView
        let undo: UndoManager
        let coordinator: TextKitEditor.Coordinator

        init(session: WorkspaceSession, window: KeyWindow, tab: ScratchTabs.Tab) throws {
            self.session = session
            self.window = window
            let id = tab.id
            let source = tab.document.source
            coordinator = TextKitEditor(initialText: source, documentID: id,
                                        canEdit: { session.canEditSource },
                                        onCompositionChange: { session.tabs.setComposing($0, in: id) }) { text in
                session.applyCommittedSource(text, to: id)
            }.makeCoordinator()
            let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            view = try #require(scroll.documentView as? NSTextView)
            undo = try #require(view.undoManager)
            window.contentView = scroll
            try #require(window.makeFirstResponder(view) && window.firstResponder === view)
        }

        func detach() {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }
    }
}
