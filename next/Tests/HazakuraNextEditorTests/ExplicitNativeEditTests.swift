import AppKit
import HazakuraNextCore
import Testing
@testable import HazakuraNextEditor

@MainActor
struct ExplicitNativeEditTests {
    @Test(arguments: ["", "前👩‍💻e\u{0301}\r\n後"])
    func insertsAtTheEndWithOneNativeUndoAndRedo(_ source: String) throws {
        let fixture = try EditorFixture(source)
        defer { fixture.detach() }
        let range = NSRange(location: source.utf16.count, length: 0)
        fixture.view.setSelectedRange(range)
        let target = try #require(fixture.capture())
        let layout = try #require(fixture.view.textLayoutManager)
        let replacement = "![画像](画像.png)"
        let result = source + replacement
        #expect(target.editor === fixture.view)
        #expect(target.range == range)
        #expect(bytes(target.source) == bytes(source))
        #expect(fixture.changes.isEmpty)
        #expect(fixture.undo.canUndo == false)

        // The explicit API does not broaden the separate Assist review contract.
        #expect(TextKitEditor.captureReviewedSelection(in: fixture.window, documentID: fixture.id) == nil)
        #expect(TextKitEditor.applyReviewedEdit(
            in: fixture.window, documentID: fixture.id, expectedSource: source, selection: range,
            replacement: replacement, resultingSource: result
        ) == false)

        try #require(fixture.apply(target, replacement))
        #expect(bytes(fixture.view.string) == bytes(result))
        #expect(fixture.changes == [bytes(result)])
        #expect(fixture.view.selectedRange() == NSRange(location: result.utf16.count, length: 0))
        try #require(fixture.undo.canUndo)
        fixture.undo.undo()
        #expect(bytes(fixture.view.string) == bytes(source))
        #expect(fixture.undo.canUndo == false)
        try #require(fixture.undo.canRedo)
        fixture.undo.redo()
        #expect(bytes(fixture.view.string) == bytes(result))
        #expect(fixture.undo.canRedo == false)
        #expect(fixture.changes == [result, source, result].map(bytes))
        #expect(fixture.window.firstResponder === fixture.view)
        #expect(fixture.view.textLayoutManager === layout)
    }

    @Test
    func selectsTheWrappedCharactersBeforePublishingTheNativeEdit() throws {
        let prefix = "前👀"
        let inner = "か\u{3099}👩‍💻"
        let suffix = "後"
        let source = prefix + inner + suffix
        let replacement = "**" + inner + "**"
        let result = prefix + replacement + suffix
        let fixture = try EditorFixture(source)
        defer { fixture.detach() }
        let originalRange = NSRange(location: prefix.utf16.count, length: inner.utf16.count)
        fixture.view.setSelectedRange(originalRange)
        let target = try #require(fixture.capture())
        let relative = NSRange(location: 2, length: inner.utf16.count)
        let expected = NSRange(location: prefix.utf16.count + relative.location, length: relative.length)
        var publishedSelections: [NSRange] = []
        fixture.state.didPublish = { [weak view = fixture.view] in
            if let view { publishedSelections.append(view.selectedRange()) }
        }

        try #require(fixture.apply(target, replacement, selectionInReplacement: relative))
        #expect(bytes(fixture.view.string) == bytes(result))
        #expect(fixture.view.selectedRange() == expected)
        #expect(fixture.changes == [bytes(result)])
        #expect(publishedSelections == [expected])

        try #require(fixture.undo.canUndo)
        fixture.undo.undo()
        #expect(bytes(fixture.view.string) == bytes(source))
        #expect(fixture.undo.canUndo == false)
        try #require(fixture.undo.canRedo)
        fixture.undo.redo()
        #expect(bytes(fixture.view.string) == bytes(result))
        #expect(fixture.undo.canRedo == false)
        #expect(fixture.changes == [result, source, result].map(bytes))
    }

    @Test(arguments: [NSRange(location: 8, length: 0), NSRange(location: 7, length: 1),
                      NSRange(location: 1, length: Int.max), NSRange(location: NSNotFound, length: 1),
                      NSRange(location: 1, length: 0), NSRange(location: 2, length: 1)])
    func rejectsInvalidReplacementSelectionWithoutEditing(_ relative: NSRange) throws {
        let fixture = try EditorFixture("前稿後")
        defer { fixture.detach() }
        let originalRange = NSRange(location: 1, length: 1)
        fixture.view.setSelectedRange(originalRange)
        let target = try #require(fixture.capture())
        // 7 UTF-16 units: offsets 1 and 3 split respectively a decomposed
        // character and an emoji. The suffix must not extend the allowed range.
        #expect(fixture.apply(target, "か\u{3099}👩‍💻", selectionInReplacement: relative) == false)
        #expect(fixture.view.string == "前稿後")
        #expect(fixture.view.selectedRange() == originalRange)
        #expect(fixture.changes.isEmpty)
        #expect(fixture.undo.canUndo == false)
    }

    @Test(arguments: [true, false])
    func rejectsBoundariesThatMergeWithSourceOutsideTheReplacement(joinsPrefix: Bool) throws {
        let source = joinsPrefix ? "か稿後" : "前稿\u{1161}後"
        let replacement = joinsPrefix ? "\u{3099}" : "\u{1100}"
        let fixture = try EditorFixture(source)
        defer { fixture.detach() }
        let originalRange = NSRange(location: 1, length: 1)
        fixture.view.setSelectedRange(originalRange)
        let target = try #require(fixture.capture())
        try #require(target.range == originalRange)
        // In isolation the whole replacement is selectable. After the edit it
        // combines with the preceding kana or following Hangul vowel jamo.
        let relative = NSRange(location: 0, length: 1)
        #expect(fixture.apply(target, replacement, selectionInReplacement: relative) == false)
        #expect(bytes(fixture.view.string) == bytes(source))
        #expect(fixture.view.selectedRange() == originalRange)
        #expect(fixture.changes.isEmpty)
        #expect(fixture.undo.canUndo == false)
    }

    @Test
    func replacesWholeCharactersLiterallyWithoutCoalescingWithPriorTyping() throws {
        let selected = "👩‍💻e\u{0301}\r\n"
        let source = "前" + selected + "後"
        let beforeExplicit = "前字" + selected + "後"
        let literal = "\"quoted\" -- é\r\n"
        let afterExplicit = "前字" + literal + "後"
        let afterTyping = "前字" + literal + "続後"
        let fixture = try EditorFixture(source)
        defer { fixture.detach() }
        fixture.view.insertText("字", replacementRange: NSRange(location: 1, length: 0))
        let range = NSRange(location: 2, length: selected.utf16.count)
        fixture.view.setSelectedRange(range)
        let target = try #require(fixture.capture())
        #expect(target.range == range)
        #expect(TextKitEditor.captureReviewedSelection(in: fixture.window, documentID: fixture.id)?.range == range)

        try #require(fixture.apply(target, literal))
        #expect(bytes(fixture.view.string) == bytes(afterExplicit))
        fixture.view.insertText("続", replacementRange: NSRange(location: 2 + literal.utf16.count, length: 0))
        #expect(bytes(fixture.view.string) == bytes(afterTyping))
        for expected in [afterExplicit, beforeExplicit, source] {
            try #require(fixture.undo.canUndo)
            fixture.undo.undo()
            #expect(bytes(fixture.view.string) == bytes(expected))
        }
        #expect(fixture.undo.canUndo == false)
        for expected in [beforeExplicit, afterExplicit, afterTyping] {
            try #require(fixture.undo.canRedo)
            fixture.undo.redo()
            #expect(bytes(fixture.view.string) == bytes(expected))
        }
        #expect(fixture.undo.canRedo == false)
        #expect(fixture.changes == [beforeExplicit, afterExplicit, afterTyping, afterExplicit, beforeExplicit,
                                    source, beforeExplicit, afterExplicit, afterTyping].map(bytes))
    }

    @Test(arguments: [2, 3, 7, 9])
    func refusesCaretInsideASurrogatePairOrExtendedGrapheme(_ offset: Int) throws {
        let source = "a👩‍💻e\u{0301}\r\nz"
        let fixture = try EditorFixture(source)
        defer { fixture.detach() }
        let requested = NSRange(location: offset, length: 0)
        // AppKit may snap this range to a whole character before capture. Exercise
        // the raw boundary directly as well, including ranges AppKit won't expose.
        #expect(TextKitEditor.characterRange(requested, in: source) == nil)
        fixture.view.setSelectedRange(requested)
        let actual = fixture.view.selectedRange()
        if actual == requested {
            #expect(fixture.capture() == nil)
        } else {
            #expect(fixture.capture()?.range == actual)
        }
        #expect(fixture.view.selectedRange() == actual)
        #expect(bytes(fixture.view.string) == bytes(source))
        #expect(fixture.changes.isEmpty)
        #expect(fixture.undo.canUndo == false)
    }

    @Test
    func refusesMovedSelectionAndMultipleSelections() throws {
        let source = "原稿です"
        let fixture = try EditorFixture(source)
        defer { fixture.detach() }
        fixture.view.setSelectedRange(NSRange(location: 0, length: 1))
        let target = try #require(fixture.capture())
        let other = NSRange(location: 1, length: 1)
        fixture.view.setSelectedRange(other)
        #expect(fixture.apply(target, "別") == false)
        #expect(fixture.view.selectedRange() == other)

        let multiple = [NSRange(location: 0, length: 1), NSRange(location: 3, length: 1)].map(NSValue.init(range:))
        fixture.view.selectedRanges = multiple
        try #require(fixture.view.selectedRanges == multiple)
        #expect(fixture.capture() == nil)
        #expect(fixture.apply(target, "別") == false)
        #expect(fixture.view.selectedRanges == multiple)
        #expect(fixture.view.string == source)
        #expect(fixture.changes.isEmpty)
        #expect(fixture.undo.canUndo == false)
    }

    @Test
    func refusesChangedSourceEvenIfCanonicallyEquivalentAndSelectionIsUnchanged() throws {
        let original = "e\u{0301}稿"
        let edited = "é稿"
        let fixture = try EditorFixture(original)
        defer { fixture.detach() }
        let caret = NSRange(location: 0, length: 0)
        fixture.view.setSelectedRange(caret)
        let target = try #require(fixture.capture())
        fixture.view.insertText("é", replacementRange: NSRange(location: 0, length: 2))
        fixture.view.setSelectedRange(caret)
        try #require(bytes(fixture.view.string) == bytes(edited))
        try #require(fixture.view.selectedRange() == target.range)

        #expect(fixture.apply(target, "別") == false)
        #expect(bytes(fixture.view.string) == bytes(edited))
        #expect(fixture.view.selectedRange() == caret)
        #expect(fixture.changes == [bytes(edited)])
        try #require(fixture.undo.canUndo)
        fixture.undo.undo()
        #expect(bytes(fixture.view.string) == bytes(original))
        #expect(fixture.undo.canUndo == false)
    }

    @Test
    func refusesAnotherNativeViewEvenWithTheSameDocumentSourceAndSelection() throws {
        let source = "原稿"
        let fixture = try EditorFixture(source)
        defer { fixture.detach() }
        let target = try #require(fixture.capture())
        let other = TextKitEditor.makeScrollView(initialText: source, documentID: fixture.id, coordinator: nil)
        let otherView = try #require(other.documentView as? NSTextView)
        fixture.window.contentView = other
        try #require(fixture.window.makeFirstResponder(otherView))
        otherView.setSelectedRange(target.range)
        let otherTarget = try #require(fixture.capture())
        #expect(otherTarget.editor === otherView)
        #expect(otherTarget.range == target.range)

        #expect(fixture.apply(target, "別") == false)
        #expect(otherView.string == source)
        #expect(otherView.selectedRange() == target.range)
        #expect(otherView.undoManager?.canUndo == false)
        #expect(fixture.changes.isEmpty)
    }

    @Test
    func refusesUnavailableEditorsAndLeavesMarkedTextUndisturbed() throws {
        let fixture = try EditorFixture("原稿")
        defer { fixture.detach() }
        let target = try #require(fixture.capture())
        #expect(TextKitEditor.captureExplicitEdit(in: fixture.window, documentID: UUID()) == nil)
        #expect(TextKitEditor.applyExplicitEdit(target, in: fixture.window, documentID: UUID(),
                                               replacement: "別", stillCurrent: { true }) == false)

        fixture.state.canEdit = { false }
        #expect(fixture.capture() == nil)
        #expect(fixture.apply(target, "別") == false)
        fixture.state.canEdit = { true }
        TextKitEditor.setActive(true, in: fixture.scroll, readOnly: true)
        #expect(fixture.capture() == nil)
        #expect(fixture.apply(target, "別") == false)
        TextKitEditor.setActive(true, in: fixture.scroll)
        try #require(fixture.window.makeFirstResponder(nil))
        #expect(fixture.capture() == nil)
        #expect(fixture.apply(target, "別") == false)
        try #require(fixture.window.makeFirstResponder(fixture.view))
        #expect(fixture.view.string == "原稿")
        #expect(fixture.undo.canUndo == false)

        fixture.view.setMarkedText("候補", selectedRange: NSRange(location: 0, length: 0),
                                   replacementRange: NSRange(location: 0, length: 0))
        try #require(fixture.view.hasMarkedText())
        let marked = fixture.view.markedRange()
        let selection = fixture.view.selectedRange()
        let uncommitted = fixture.view.string
        #expect(fixture.capture() == nil)
        #expect(fixture.apply(target, "別") == false)
        #expect(fixture.view.hasMarkedText())
        #expect(fixture.view.markedRange() == marked)
        #expect(fixture.view.selectedRange() == selection)
        #expect(fixture.view.string == uncommitted)
        #expect(fixture.changes.isEmpty)
    }

    @Test(arguments: [false, true])
    func rechecksSelectionDuringNativePreflightBeforeRegisteringUndo(movesFromEditPolicy: Bool) throws {
        let fixture = try EditorFixture("原稿")
        defer { fixture.detach() }
        let target = try #require(fixture.capture())
        let moved = NSRange(location: 1, length: 0)
        var checksInsideTransaction = 0
        let moveDuringNativePreflight: @MainActor () -> Bool = { [view = fixture.view] in
            if view.isProcessingEdit {
                checksInsideTransaction += 1
                if checksInsideTransaction == 2 { view.setSelectedRange(moved) }
            }
            return true
        }
        if movesFromEditPolicy { fixture.state.canEdit = moveDuringNativePreflight }
        #expect(fixture.apply(target, "別", stillCurrent: {
            movesFromEditPolicy || moveDuringNativePreflight()
        }) == false)
        #expect(checksInsideTransaction == 2)
        #expect(fixture.view.selectedRange() == moved)
        #expect(fixture.view.string == "原稿")
        #expect(fixture.changes.isEmpty)
        #expect(fixture.undo.canUndo == false)
        #expect(fixture.undo.canRedo == false)
    }

    @Test(arguments: [EditorSourceAdmission.Rejection.paragraphTooLong, .tooManyLines])
    func rejectionLeavesEarlierNativeRedoHistoryIntact(_ expected: EditorSourceAdmission.Rejection) throws {
        let fixture = try EditorFixture("末")
        defer { fixture.detach() }
        fixture.view.insertText("前", replacementRange: NSRange(location: 0, length: 0))
        try #require(fixture.undo.canUndo)
        fixture.undo.undo()
        try #require(fixture.undo.canRedo)
        fixture.view.setSelectedRange(NSRange(location: 0, length: 0))
        let target = try #require(fixture.capture())
        let overLimit = switch expected {
        case .paragraphTooLong: String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes)
        case .tooManyLines: String(repeating: "\n", count: EditorSourceAdmission.maximumLineCount)
        }
        var rejections: [EditorSourceAdmission.Rejection] = []

        #expect(fixture.apply(target, "", onLimitExceeded: { rejections.append($0) }) == false)
        #expect(fixture.apply(target, "別", stillCurrent: { false }) == false)
        #expect(fixture.apply(target, overLimit, onLimitExceeded: { rejections.append($0) }) == false)
        #expect(rejections == [expected])
        #expect(fixture.view.string == "末")
        #expect(fixture.view.selectedRange() == target.range)
        #expect(fixture.changes == ["前末", "末"].map(bytes))
        #expect(fixture.undo.canUndo == false)
        try #require(fixture.undo.canRedo)
        fixture.undo.redo()
        #expect(fixture.view.string == "前末")
        #expect(fixture.undo.canRedo == false)
    }

    private func bytes(_ source: String) -> [UInt8] { Array(source.utf8) }

    @MainActor
    private final class State {
        var changes: [[UInt8]] = []
        var canEdit: @MainActor () -> Bool = { true }
        var didPublish: @MainActor () -> Void = {}
    }

    @MainActor
    private final class EditorFixture {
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
            // Use the real native buffer and storage-backed notification path.
            let state = State()
            self.state = state
            coordinator = TextKitEditor.Coordinator(canEdit: { state.canEdit() }) {
                state.changes.append(Array($0.utf8))
                state.didPublish()
            }
            scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            view = try #require(scroll.documentView as? MarkdownTextView)
            undo = try #require(view.undoManager)
            scroll.frame = frame
            window.contentView = scroll
            try #require(window.makeFirstResponder(view))
            try #require(window.firstResponder === view)
        }

        func detach() { window.contentView = nil }

        func capture() -> ExplicitEditTarget? {
            TextKitEditor.captureExplicitEdit(in: window, documentID: id)
        }

        func apply(_ target: ExplicitEditTarget, _ replacement: String, selectionInReplacement: NSRange? = nil,
                   onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in },
                   stillCurrent: @escaping @MainActor () -> Bool = { true }) -> Bool {
            TextKitEditor.applyExplicitEdit(target, in: window, documentID: id, replacement: replacement,
                                            selectionInReplacement: selectionInReplacement,
                                            onLimitExceeded: onLimitExceeded, stillCurrent: stillCurrent)
        }
    }
}
