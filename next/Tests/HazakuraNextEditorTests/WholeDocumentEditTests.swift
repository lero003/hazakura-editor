import AppKit
import HazakuraNextCore
import Testing
@testable import HazakuraNextEditor

@MainActor
struct WholeDocumentEditTests {
    @Test(arguments: [("", "前👩‍💻e\u{0301}\r\n後"), ("前👩‍💻e\u{0301}\r\n後", ""),
                      ("前👩‍💻e\u{0301}\r\n後", "前👩‍💻é\r\n後")])
    func appliesExactBytesAndReportsOneChangePerApplyUndoAndRedo(source: String, replacement: String) throws {
        let editor = try EditorFixture(source)
        defer { editor.detach() }
        let layoutManager = try #require(editor.view.textLayoutManager)
        editor.view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(editor.changes.isEmpty)
        #expect(editor.undo.canUndo == false)

        let applied = editor.apply(source, replacement)
        #expect(applied)
        #expect(bytes(editor.view.string) == bytes(replacement))
        #expect(editor.changes == [bytes(replacement)])
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        #expect(bytes(editor.view.string) == bytes(source))
        #expect(editor.undo.canUndo == false)
        try #require(editor.undo.canRedo)
        editor.undo.redo()
        #expect(bytes(editor.view.string) == bytes(replacement))
        #expect(editor.undo.canRedo == false)
        #expect(editor.changes == [replacement, source, replacement].map(bytes))
        #expect(editor.view.textLayoutManager === layoutManager)
        #expect(editor.window.firstResponder === editor.view)
    }

    @Test
    func oneUndoRestoresTheDraftWithoutConsumingEarlierOrLaterTyping() throws {
        let editor = try EditorFixture("原稿")
        defer { editor.detach() }
        editor.view.insertText("前", replacementRange: NSRange(location: 0, length: 0))
        let draft = "前原稿"
        let revision = "版\r\n旧稿"
        editor.view.setSelectedRange(NSRange(location: 1, length: 1))

        let applied = editor.apply(draft, revision)
        #expect(applied)
        #expect(bytes(editor.view.string) == bytes(revision))
        editor.view.insertText("続", replacementRange: NSRange(location: revision.utf16.count, length: 0))
        #expect(bytes(editor.view.string) == bytes(revision + "続"))
        for expected in [revision, draft, "原稿"] {
            try #require(editor.undo.canUndo)
            editor.undo.undo()
            #expect(bytes(editor.view.string) == bytes(expected))
        }
        #expect(editor.undo.canUndo == false)
    }

    @Test(arguments: ["", "e\u{0301}稿"])
    func refusesByteIdenticalReplacementIncludingEmptyToEmpty(_ source: String) throws {
        let editor = try EditorFixture(source)
        defer { editor.detach() }
        let selection = NSRange(location: source.utf16.count, length: 0)
        editor.view.setSelectedRange(selection)

        #expect(editor.apply(source, source) == false)
        #expect(bytes(editor.view.string) == bytes(source))
        #expect(editor.view.selectedRange() == selection)
        #expect(editor.changes.isEmpty)
        #expect(editor.undo.canUndo == false)
    }

    @Test
    func refusesExpectedSourceThatIsOnlyCanonicallyEquivalent() throws {
        let source = "前👩‍💻e\u{0301}\r\n後"
        let editor = try EditorFixture(source)
        defer { editor.detach() }

        #expect(editor.apply("前👩‍💻é\r\n後", "別の版") == false)
        #expect(bytes(editor.view.string) == bytes(source))
        #expect(editor.changes.isEmpty)
        #expect(editor.undo.canUndo == false)
    }

    @Test
    func refusesStaleTargetInNativePreflightWithoutOpeningAnUndoGroup() throws {
        let editor = try EditorFixture("原稿")
        defer { editor.detach() }
        editor.view.insertText("前", replacementRange: NSRange(location: 0, length: 0))
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try #require(editor.undo.canRedo)
        let selection = editor.view.selectedRanges
        var transactionChecks = 0
        do {
            let observer = NotificationCenter.default.addObserver(
                forName: .NSUndoManagerDidOpenUndoGroup, object: editor.undo, queue: nil
            ) { _ in Issue.record("Stale target opened an undo group.") }
            defer { NotificationCenter.default.removeObserver(observer) }

            let applied = editor.apply("原稿", "別の版", stillCurrent: {
                if editor.view.isProcessingEdit { transactionChecks += 1 }
                return transactionChecks < 2
            })
            #expect(applied == false)
        }
        #expect(transactionChecks == 2)
        #expect(editor.view.string == "原稿")
        #expect(editor.view.selectedRanges == selection)
        #expect(editor.changes == ["前原稿", "原稿"].map(bytes))
        #expect(editor.undo.canUndo == false)
        try #require(editor.undo.canRedo)
        editor.undo.redo()
        #expect(editor.view.string == "前原稿")
    }

    @Test
    func refusesWrongDocumentUnfocusedReadOnlyLockedAndMultipleSelectionTargets() throws {
        let source = "原稿です"
        let editor = try EditorFixture(source)
        defer { editor.detach() }
        let replacement = "別の版"
        #expect(TextKitEditor.applyWholeDocumentEdit(in: editor.window, documentID: UUID(), expectedSource: source,
                                                     replacement: replacement, stillCurrent: { true }) == false)
        let lostFocus = editor.window.makeFirstResponder(nil)
        try #require(lostFocus)
        try #require(editor.window.firstResponder !== editor.view)
        #expect(editor.apply(source, replacement) == false)
        let focused = editor.window.makeFirstResponder(editor.view)
        try #require(focused)
        TextKitEditor.setActive(true, in: editor.scroll, readOnly: true)
        #expect(editor.apply(source, replacement) == false)
        TextKitEditor.setActive(true, in: editor.scroll)
        editor.state.allowsEdit = false
        #expect(editor.apply(source, replacement) == false)
        editor.state.allowsEdit = true

        let ranges = [NSRange(location: 0, length: 1), NSRange(location: 3, length: 1)].map(NSValue.init(range:))
        editor.view.selectedRanges = ranges
        try #require(editor.view.selectedRanges == ranges)
        #expect(editor.apply(source, replacement) == false)
        #expect(editor.view.selectedRanges == ranges)
        #expect(editor.view.string == source)
        #expect(editor.changes.isEmpty)
        #expect(editor.undo.canUndo == false)
    }

    @Test
    func leavesMarkedTextAndSelectionUndisturbedEvenIfTheExpectedBytesMatch() throws {
        let editor = try EditorFixture("原稿")
        defer { editor.detach() }
        editor.view.setMarkedText("仮", selectedRange: NSRange(location: 1, length: 0),
                                  replacementRange: NSRange(location: 0, length: 1))
        try #require(editor.view.hasMarkedText())
        let uncommitted = editor.view.string
        let marked = editor.view.markedRange()
        let selection = editor.view.selectedRanges

        #expect(editor.apply(uncommitted, "別の版") == false)
        #expect(editor.view.hasMarkedText())
        #expect(editor.view.markedRange() == marked)
        #expect(editor.view.selectedRanges == selection)
        #expect(bytes(editor.view.string) == bytes(uncommitted))
        #expect(editor.changes.isEmpty)
    }

    @Test(arguments: [EditorSourceAdmission.Rejection.paragraphTooLong, .tooManyLines])
    func reportsReplacementBudgetRejectionWithoutEditing(_ limit: EditorSourceAdmission.Rejection) throws {
        let editor = try EditorFixture("原稿")
        defer { editor.detach() }
        let selection = NSRange(location: 0, length: 1)
        editor.view.setSelectedRange(selection)
        let replacement = switch limit {
        case .paragraphTooLong: String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes + 1)
        case .tooManyLines: String(repeating: "\n", count: EditorSourceAdmission.maximumLineCount)
        }
        var rejected: [EditorSourceAdmission.Rejection] = []

        let applied = editor.apply("原稿", replacement, onLimitExceeded: { rejected.append($0) })
        #expect(applied == false)
        #expect(rejected == [limit])
        #expect(editor.view.selectedRange() == selection)
        #expect(editor.view.string == "原稿")
        #expect(editor.changes.isEmpty)
        #expect(editor.undo.canUndo == false)
    }

    private func bytes(_ value: String) -> [UInt8] { Array(value.utf8) }

    @MainActor
    private final class EditorFixture {
        @MainActor
        final class State {
            var allowsEdit = true
            var changes: [[UInt8]] = []
        }

        let id = UUID()
        let window: NSWindow
        let scroll: NSScrollView
        let view: MarkdownTextView
        let undo: UndoManager
        let state: State
        private let coordinator: TextKitEditor.Coordinator
        var changes: [[UInt8]] { state.changes }

        init(_ source: String) throws {
            let frame = NSRect(x: 0, y: 0, width: 360, height: 240)
            window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
            let state = State()
            self.state = state
            coordinator = TextKitEditor.Coordinator(canEdit: { state.allowsEdit }) { state.changes.append(Array($0.utf8)) }
            scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            view = try #require(scroll.documentView as? MarkdownTextView)
            undo = try #require(view.undoManager)
            scroll.frame = frame
            window.contentView = scroll
            let focused = window.makeFirstResponder(view)
            try #require(focused)
            try #require(window.firstResponder === view)
        }

        func detach() { window.contentView = nil }

        func apply(_ expectedSource: String, _ replacement: String,
                   onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in },
                   stillCurrent: @escaping @MainActor () -> Bool = { true }) -> Bool {
            TextKitEditor.applyWholeDocumentEdit(in: window, documentID: id, expectedSource: expectedSource,
                                                replacement: replacement, onLimitExceeded: onLimitExceeded,
                                                stillCurrent: stillCurrent)
        }
    }
}
