import AppKit
import HazakuraNextCore
import Testing
@testable import HazakuraNextEditor

@MainActor
struct TextKitEditorTests {
    @Test
    func opensMarkdownInAnEditableTextKit2View() throws {
        let markdown = "# 見出し 👩‍💻\r\n- \"quoted\" -- `e\u{0301}`\n\t本文  \n"
        let scrollView = TextKitEditor.makeScrollView(initialText: markdown, coordinator: nil)
        let textView = try #require(scrollView.documentView as? NSTextView)

        #expect(textView.textLayoutManager != nil)
        #expect(textView.string.utf8.elementsEqual(markdown.utf8))
        #expect(textView.isEditable)
        #expect(textView.allowsUndo)
        #expect(textView.isRichText == false)
        #expect(textView.importsGraphics == false)
        #expect(textView.isAutomaticQuoteSubstitutionEnabled == false)
        #expect(textView.isAutomaticDashSubstitutionEnabled == false)
        #expect(textView.isAutomaticTextReplacementEnabled == false)
        #expect(textView.isAutomaticSpellingCorrectionEnabled == false)
        #expect(textView.isAutomaticLinkDetectionEnabled == false)
        #expect(textView.isAutomaticDataDetectionEnabled == false)
        #expect(textView.smartInsertDeleteEnabled == false)
    }

    @Test func displayPreferencesPreserveSourceSelectionAndUndoAcrossWrapChanges() throws {
        let source = "あ\tい う\n" + String(repeating: "日本語", count: 80)
        let scroll = TextKitEditor.makeScrollView(initialText: source, coordinator: nil)
        let text = try #require(scroll.documentView as? NSTextView)
        let selection = NSRange(location: 2, length: 1)
        text.setSelectedRange(selection)
        for wraps in [false, true] {
            TextKitEditor.setDisplayPreferences(.init(wraps: wraps, invisibles: true, spelling: true, tabWidth: 8,
                                                       focusSize: 26, typewriter: false), in: scroll)
            #expect(text.textContainer?.widthTracksTextView == wraps)
            #expect(scroll.hasHorizontalScroller == !wraps)
            #expect(text.isContinuousSpellCheckingEnabled)
            #expect((text.defaultParagraphStyle?.defaultTabInterval ?? 0) > 0)
            #expect(text.selectedRange() == selection)
            #expect(text.string.utf8.elementsEqual(source.utf8))
            #expect(text.undoManager?.canUndo != true)
        }
    }

    @Test
    func presentationTextSizeChangesWithoutTouchingSourceOrSelection() throws {
        let source = "# 見出し\n本文です。\n"
        let scrollView = TextKitEditor.makeScrollView(initialText: source, textSize: 14, coordinator: nil)
        let view = try #require(scrollView.documentView as? NSTextView)
        let selection = NSRange(location: 2, length: 1)
        view.setSelectedRange(selection)
        #expect(view.font?.pointSize == 14)

        TextKitEditor.setTextSize(16, in: scrollView)
        #expect(view.font?.pointSize == 16)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.selectedRange() == selection)

        TextKitEditor.setFocusLayout(true, in: scrollView)
        #expect(view.font?.pointSize == 20)
        TextKitEditor.setTextSize(18, in: scrollView)
        #expect(view.font?.pointSize == 22)
        TextKitEditor.setFocusLayout(false, in: scrollView)
        #expect(view.font?.pointSize == 18)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.selectedRange() == selection)
    }

    @Test
    func focusLayoutDrawsOnlyVerifiedHeadingMarkersAndClearsThemOnEdit() async throws {
        let heading = String(repeating: "見出し", count: 15)
        let source = "前書き👩‍💻\r\n\r\n## \(heading) ##\r\n\r\n```\r\n# コード\r\n```"
        let marker = NSRange(location: "前書き👩‍💻\r\n\r\n".utf16.count, length: 2)
        let closingMarker = NSRange(location: marker.upperBound + " \(heading) ".utf16.count, length: 2)
        let expectedMarkers = [marker, closingMarker]
        var changes: [String] = []
        let coordinator = TextKitEditor.Coordinator { changes.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let manager = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage?.textStorage)
        let undo = try #require(view.undoManager)
        let selection = NSRange(location: marker.location + marker.length + 1, length: 2)
        view.setSelectedRange(selection)

        func coloredRanges() -> [NSRange] {
            var ranges: [NSRange] = []
            let start = manager.documentRange.location
            manager.enumerateRenderingAttributes(from: start, reverse: false) { manager, attributes, range in
                if attributes[.foregroundColor] as? NSColor == .secondaryLabelColor {
                    ranges.append(NSRange(location: manager.offset(from: start, to: range.location),
                                          length: manager.offset(from: range.location, to: range.endLocation)))
                }
                return true
            }
            return ranges
        }
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(coloredRanges() == expectedMarkers)
        #expect(storage.attribute(.foregroundColor, at: marker.location, effectiveRange: nil) as? NSColor != .secondaryLabelColor)
        #expect(view.selectedRange() == selection)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(changes.isEmpty)
        func laidOutHeadingLines() throws -> Int {
            let start = try #require(manager.location(manager.documentRange.location, offsetBy: marker.location))
            var count: Int?
            manager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
                count = fragment.textLineFragments.count
                return false
            }
            return try #require(count)
        }
        resizeEditor(scrollView, width: 1100)
        let wideLines = try laidOutHeadingLines()
        resizeEditor(scrollView, width: 180)
        #expect(try laidOutHeadingLines() > wideLines)
        #expect(coloredRanges() == expectedMarkers)

        view.insertText("a", replacementRange: NSRange(location: marker.location, length: 0))
        #expect(coloredRanges().isEmpty)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(coloredRanges().isEmpty)
        undo.undo()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(coloredRanges() == expectedMarkers)
        #expect(view.string.utf8.elementsEqual(source.utf8))

        view.setSelectedRange(NSRange(location: marker.location, length: 0))
        setMarkedText("未確定", in: view)
        try #require(view.hasMarkedText())
        #expect(coloredRanges().isEmpty)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(coloredRanges().isEmpty)
        setMarkedText("", in: view)
        view.unmarkText()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(coloredRanges() == expectedMarkers)

        // An approved native preflight need not be followed by an edit.
        let preflight = view.shouldChangeText(inRanges: [NSValue(range: selection)], replacementStrings: ["未使用"])
        try #require(preflight)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(coloredRanges() == expectedMarkers)

        TextKitEditor.setFocusLayout(false, in: scrollView)
        #expect(coloredRanges().isEmpty)
        #expect(view.textLayoutManager === manager)
        #expect(view.undoManager === undo)
        #expect(changes.count == 2)
    }

    @Test
    func focusLayoutDimsOnlyTheQuoteMarkerAndRestoresItAfterUndo() async throws {
        let prefix = "前書き👩‍💻 e\u{0301} > 本文中の記号\r\n\r\n"
        let body = "引用の本文 👩‍💻"
        let quote = "> " + body
        let suffix = "\r\n\r\n```\r\n> コード内の記号\r\n```"
        let source = prefix + quote + suffix
        let marker = NSRange(location: prefix.utf16.count, length: 1)
        let bodyRange = NSRange(location: marker.upperBound + 1, length: body.utf16.count)
        var changes: [[UInt8]] = []
        let coordinator = TextKitEditor.Coordinator { changes.append(Array($0.utf8)) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let manager = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage?.textStorage)
        let undo = try #require(view.undoManager)

        func dimmedRanges() -> [NSRange] {
            var ranges: [NSRange] = []
            let start = manager.documentRange.location
            manager.enumerateRenderingAttributes(from: start, reverse: false) { manager, attributes, range in
                if attributes[.foregroundColor] as? NSColor == .secondaryLabelColor {
                    ranges.append(NSRange(location: manager.offset(from: start, to: range.location),
                                          length: manager.offset(from: range.location, to: range.endLocation)))
                }
                return true
            }
            return ranges
        }

        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(dimmedRanges().isEmpty)

        TextKitEditor.setFocusLayout(true, in: scrollView)
        let focusFont = try #require(view.font)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(dimmedRanges() == [marker], "Only the quote prefix, not the body or the other > characters, is dimmed.")
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(changes.isEmpty)
        #expect(storage.attribute(.foregroundColor, at: marker.location, effectiveRange: nil) as? NSColor != .secondaryLabelColor)
        storage.enumerateAttributes(in: bodyRange, options: []) { attributes, _, _ in
            #expect(attributes[.font] as? NSFont == focusFont)
            #expect(attributes[.foregroundColor] as? NSColor != .secondaryLabelColor)
        }

        // Make the same > an ordinary inline character without deleting it.
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        view.insertText("x", replacementRange: NSRange(location: marker.location, length: 0))
        view.breakUndoCoalescing()
        undo.endUndoGrouping()
        let edited = prefix + "x" + quote + suffix
        #expect(dimmedRanges().isEmpty)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(dimmedRanges().isEmpty)
        #expect(view.string.utf8.elementsEqual(edited.utf8))

        try #require(undo.canUndo)
        undo.undo()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(dimmedRanges() == [marker])
        #expect(view.string.utf8.elementsEqual(source.utf8))

        TextKitEditor.setFocusLayout(false, in: scrollView)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(dimmedRanges().isEmpty)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(changes == [Array(edited.utf8), Array(source.utf8)])
    }

    @Test
    func focusLayoutStylesTheSetextTitleAndUnderlineButNotAThematicBreak() async throws {
        let title = "題名👩‍💻"
        let prefix = title + "\r\n"
        let source = prefix + "====\r\n\r\n----"
        let expected = NSRange(location: prefix.utf16.count, length: 4)
        let coordinator = TextKitEditor.Coordinator { _ in Issue.record("Styling must not commit an edit.") }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let manager = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage?.textStorage)
        let baseFont = try #require(storage.attribute(.font, at: expected.location, effectiveRange: nil) as? NSFont)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)

        expectHeadingBodyFont(in: storage, baseFont: baseFont, body: NSRange(location: 0, length: title.utf16.count))
        var colored: [NSRange] = []
        let origin = manager.documentRange.location
        manager.enumerateRenderingAttributes(from: origin, reverse: false) { manager, attributes, range in
            if attributes[.foregroundColor] as? NSColor == .secondaryLabelColor {
                colored.append(NSRange(location: manager.offset(from: origin, to: range.location),
                                       length: manager.offset(from: range.location, to: range.endLocation)))
            }
            return true
        }
        #expect(colored == [expected])
        #expect(storage.attribute(.foregroundColor, at: expected.location, effectiveRange: nil) as? NSColor != .secondaryLabelColor)
        #expect(view.string.utf8.elementsEqual(source.utf8))
    }

    @Test
    func focusMarkersRetireWhenStorageMovesOrRemovesTheirRanges() async throws {
        let source = "本文\n\n# 一\n\n## 二"
        let coordinator = TextKitEditor.Coordinator { _ in }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let manager = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage?.textStorage)

        func countMarkerRanges() -> Int {
            var count = 0
            manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attributes, _ in
                if attributes[.foregroundColor] as? NSColor == .secondaryLabelColor { count += 1 }
                return true
            }
            return count
        }
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        try #require(countMarkerRanges() == 2)
        let start = manager.documentRange.location
        let underlineEnd = try #require(manager.location(start, offsetBy: 1))
        let underline = try #require(NSTextRange(location: start, end: underlineEnd))
        manager.addRenderingAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, for: underline)

        // Bypass the text view's pre-edit hook, as a native storage edit can do.
        storage.replaceCharacters(in: NSRange(location: 2, length: storage.length - 2), with: "")
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(countMarkerRanges() == 0)
        var underlineSurvives = false
        manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attributes, _ in
            underlineSurvives = underlineSurvives || attributes[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue
            return true
        }
        #expect(underlineSurvives)
        #expect(view.string == "本文")
    }

    @Test
    func focusLayoutCentersTheTextColumnAndAdaptsToANarrowReadOnlyViewport() throws {
        let source = "# 原文 👩‍💻\r\nか\u{3099}\n"
        let scrollView = TextKitEditor.makeScrollView(
            initialText: source, isReadOnly: true, isFocusLayout: true, coordinator: nil
        )
        let textView = try #require(scrollView.documentView as? NSTextView)
        let container = try #require(textView.textContainer)
        // Exercise a scroller that takes up horizontal space, not just an overlaid scroller.
        scrollView.scrollerStyle = .legacy
        scrollView.autohidesScrollers = false

        for width: CGFloat in [1500, 950, 320, 80] {
            resizeEditor(scrollView, width: width)
            let viewport = scrollView.contentView.bounds.width
            let leftGutter = textView.textContainerOrigin.x + container.lineFragmentPadding
            let textWidth = container.size.width - 2 * container.lineFragmentPadding
            let rightGutter = viewport - leftGutter - textWidth

            #expect(abs(leftGutter - rightGutter) <= 1)
            if width == 1500 {
                #expect(viewport - textWidth >= 200, "A very wide viewport should still narrow the column.")
            } else if width == 950 {
                #expect(viewport < width)
                #expect(abs(textWidth - 720) <= 1)
            } else {
                #expect(textWidth >= viewport * 0.75)
            }
            #expect(textView.textContainerInset.height > 12)
        }

        #expect(textView.isSelectable)
        #expect(textView.isEditable == false)
        #expect(textView.undoManager == nil)
        let selection = NSRange(location: 0, length: 2)
        textView.setSelectedRange(selection)
        textView.insertText("別", replacementRange: selection)
        #expect(textView.selectedRange() == selection)
        #expect(textView.string.utf8.elementsEqual(source.utf8))
    }

    @Test
    func focusLayoutWaitsForCompositionBeforeSchedulingAnotherHeadingScan() async throws {
        let coordinator = TextKitEditor.Coordinator { _ in }
        let scroll = TextKitEditor.makeScrollView(initialText: "# 見出し\n本文", isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scroll)
        defer { TextKitEditor.dismantleNSView(scroll, coordinator: coordinator); window.contentView = nil }
        let editor = try #require(scroll.documentView as? MarkdownTextView)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scroll)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        setMarkedText("へんかん", in: editor)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scroll)
        try #require(editor.hasMarkedText())
        for _ in 0..<3 { editor.updateHeadingMarkers() }
        #expect(editor.headingMarkers.update == nil)
        editor.insertText("変換", replacementRange: implicitRange)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scroll)
        #expect(editor.headingMarkers.hasBodyFont)
        #expect(editor.string == "# 見出し\n本文変換")
    }

    @Test
    func typewriterCentersTheCommittedInsertionLineInFocusMode() throws {
        let source = (0..<90).map { "第\($0)行の本文" }.joined(separator: "\n")
        let scroll = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: nil)
        let window = makeWindow(containing: scroll)
        defer { window.contentView = nil }
        let editor = try #require(scroll.documentView as? NSTextView)
        TextKitEditor.setDisplayPreferences(.init(wraps: true, invisibles: false, spelling: false,
                                                 tabWidth: 4, focusSize: 20, typewriter: true), in: scroll)
        try #require(window.makeFirstResponder(editor))
        let location = (source as NSString).range(of: "第45行").location
        editor.setSelectedRange(NSRange(location: location, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        editor.insertText("追加", replacementRange: implicitRange)
        let caret = editor.convert(window.convertFromScreen(
            editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)), from: nil)
        try #require(caret.height > 0)
        #expect(abs(scroll.documentVisibleRect.midY - caret.midY) <= 2)
        #expect(editor.string == (source as NSString).replacingCharacters(in: NSRange(location: location, length: 0), with: "追加"))
    }

    @Test
    func focusLayoutTogglePreservesSourceSelectionUndoAndTheNativeEditor() throws {
        let source = "# 原稿 👩‍💻\r\n- `e\u{0301}`\r" + String(repeating: "本文\n", count: 120)
        let insertion = "冒頭\n"
        var reported: [[UInt8]] = []
        let coordinator = TextKitEditor.Coordinator { reported.append(Array($0.utf8)) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        resizeEditor(scrollView, width: 1300)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let layoutManager = try #require(textView.textLayoutManager)
        let storage = try #require(textView.textContentStorage?.textStorage)
        let undoManager = try #require(textView.undoManager)
        let normalInset = textView.textContainerInset
        let font = try #require(textView.font)
        #expect(normalInset == NSSize(width: 24, height: 22))

        textView.insertText(insertion, replacementRange: NSRange(location: 0, length: 0))
        let selection = NSRange(location: 0, length: 2)
        textView.setSelectedRange(selection)
        // Sample a laid-out line, not only NSTextView's typing attributes.
        func firstLineHeight() throws -> CGFloat {
            var height: CGFloat?
            layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: [.ensuresLayout]) {
                height = $0.textLineFragments.first?.typographicBounds.height
                return false
            }
            return try #require(height)
        }
        let normalLineHeight = try firstLineHeight()

        TextKitEditor.setFocusLayout(true, in: scrollView)
        #expect(textView.textContainerInset.width > normalInset.width)
        #expect(textView.textContainerInset.height > normalInset.height)
        #expect(scrollView.documentView === textView)
        #expect(textView.textLayoutManager === layoutManager)
        #expect(textView.textContentStorage?.textStorage === storage)
        #expect(textView.undoManager === undoManager)
        #expect((textView.font?.pointSize ?? 0) > font.pointSize)
        #expect(try firstLineHeight() > normalLineHeight)
        #expect(textView.selectedRange() == selection)
        #expect(window.firstResponder === textView)
        #expect(textView.string.utf8.elementsEqual((insertion + source).utf8))
        #expect(reported == [Array((insertion + source).utf8)])

        undoManager.undo()
        #expect(textView.string.utf8.elementsEqual(source.utf8))
        #expect(try firstLineHeight() > normalLineHeight)
        try #require(undoManager.canRedo)
        let undoneSelection = textView.selectedRange()
        window.makeFirstResponder(nil)
        TextKitEditor.setFocusLayout(false, in: scrollView)
        #expect(textView.textContainerInset == normalInset)
        #expect(textView.font == font)
        #expect(textView.selectedRange() == undoneSelection)
        #expect(window.firstResponder === window)
        #expect(undoManager.canUndo == false)
        #expect(undoManager.canRedo)
        undoManager.redo()
        #expect(textView.string.utf8.elementsEqual((insertion + source).utf8))
        #expect(try firstLineHeight() == normalLineHeight)
        #expect(reported == [Array((insertion + source).utf8), Array(source.utf8), Array((insertion + source).utf8)])
        #expect(textView.textLayoutManager === layoutManager)
    }

    @Test
    func focusHeadingTypographyPreservesNativeHistoryAndClearsOnCharacterEdit() async throws {
        let prefix = "前書き👩‍💻\r\n\r\n"
        let heading = "桜の見出し 👩‍💻"
        let tail = "\(heading) ##\r\n\r\n続き e\u{0301}"
        let source = prefix + "x# " + tail
        let headed = prefix + "## " + tail
        let markerStart = prefix.utf16.count
        let body = NSRange(location: markerStart + 3, length: heading.utf16.count)
        var reported: [[UInt8]] = []
        let coordinator = TextKitEditor.Coordinator { reported.append(Array($0.utf8)) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let manager = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage?.textStorage)
        let baseFont = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let undo = try #require(view.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        view.insertText("#", replacementRange: NSRange(location: markerStart, length: 1))
        view.breakUndoCoalescing()
        undo.endUndoGrouping()
        try #require(undo.canUndo)
        let selection = NSRange(location: body.location, length: 2)
        view.setSelectedRange(selection)
        let typingFont = view.typingAttributes[.font] as? NSFont

        func headingLineHeight() throws -> CGFloat {
            let location = try #require(manager.location(manager.documentRange.location, offsetBy: body.location))
            var height: CGFloat?
            manager.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) {
                height = $0.textLineFragments.first?.typographicBounds.height
                return false
            }
            return try #require(height)
        }
        let baseLineHeight = try headingLineHeight()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        #expect(try headingLineHeight() > baseLineHeight)
        expectHeadingBodyFont(in: storage, baseFont: baseFont, body: body)
        #expect(view.string.utf8.elementsEqual(headed.utf8))
        #expect(reported == [Array(headed.utf8)])
        #expect(view.selectedRange() == selection)
        #expect(view.typingAttributes[.font] as? NSFont == typingFont)
        #expect(window.firstResponder === view)
        #expect(view.textLayoutManager === manager)
        #expect(view.undoManager === undo)

        // Check the old buffer before AppKit replays any characters, not just after re-projection.
        let probe = UndoReplayProbe {
            #expect(view.string.utf8.elementsEqual(headed.utf8))
            self.expectHeadingBodyFont(in: storage, baseFont: baseFont)
        }
        let notifications = NotificationCenter.default
        notifications.addObserver(probe, selector: #selector(UndoReplayProbe.willUndo(_:)),
                                  name: Notification.Name.NSUndoManagerWillUndoChange, object: undo)
        defer { notifications.removeObserver(probe) }
        undo.undo()
        #expect(probe.calls == 1)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        let undoneSelection = view.selectedRange()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        expectHeadingBodyFont(in: storage, baseFont: baseFont)
        #expect(view.selectedRange() == undoneSelection)
        #expect(undo.canUndo == false)
        try #require(undo.canRedo)
        undo.redo()
        let redoneSelection = view.selectedRange()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        expectHeadingBodyFont(in: storage, baseFont: baseFont, body: body)
        #expect(view.string.utf8.elementsEqual(headed.utf8))
        #expect(view.selectedRange() == redoneSelection)

        // A normal insertion that demotes the active heading retires its old font synchronously.
        undo.beginUndoGrouping()
        view.insertText("x", replacementRange: NSRange(location: markerStart, length: 0))
        view.breakUndoCoalescing()
        undo.endUndoGrouping()
        let demoted = prefix + "x## " + tail
        expectHeadingBodyFont(in: storage, baseFont: baseFont)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        expectHeadingBodyFont(in: storage, baseFont: baseFont)
        #expect(view.string.utf8.elementsEqual(demoted.utf8))
        #expect(reported == [headed, source, headed, demoted].map { Array($0.utf8) })
    }

    @Test(arguments: [true, false])
    func focusHeadingTypographyWaitsForMarkedTextToCommitOrCancel(commits: Bool) async throws {
        let heading = "題名👩‍💻"
        let prefix = "## "
        let tail = " ##\r\n\r\n本文 e\u{0301}"
        let source = prefix + heading + tail
        let body = NSRange(location: prefix.utf16.count, length: heading.utf16.count)
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let storage = try #require(view.textContentStorage?.textStorage)
        let baseFont = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        expectHeadingBodyFont(in: storage, baseFont: baseFont, body: body)
        #expect(events.isEmpty)

        view.setSelectedRange(NSRange(location: body.upperBound, length: 0))
        setMarkedText("かな", in: view)
        try #require(view.hasMarkedText())
        expectHeadingBodyFont(in: storage, baseFont: baseFont)
        let markedRange = view.markedRange()
        let markedSelection = view.selectedRange()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        expectHeadingBodyFont(in: storage, baseFont: baseFont)
        #expect(view.string.utf8.elementsEqual((prefix + heading + "かな" + tail).utf8))
        #expect(view.markedRange() == markedRange)
        #expect(view.selectedRange() == markedSelection)
        #expect(events == [.composing(true)])

        let committedInput = commits ? "仮名" : ""
        let expected = prefix + heading + committedInput + tail
        if commits {
            view.insertText(committedInput, replacementRange: implicitRange)
        } else {
            setMarkedText("", in: view)
            view.unmarkText()
        }
        #expect(view.hasMarkedText() == false)
        let finalSelection = view.selectedRange()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        let finalBody = NSRange(location: body.location, length: body.length + committedInput.utf16.count)
        expectHeadingBodyFont(in: storage, baseFont: baseFont, body: finalBody)
        #expect(view.string.utf8.elementsEqual(expected.utf8))
        #expect(view.selectedRange() == finalSelection)
        #expect(events == (commits ? [.composing(true), .source(expected), .composing(false)]
                                  : [.composing(true), .composing(false)]))
    }

    @Test
    func retiringFocusLayoutDuringFontNotificationDoesNotPublishOldPresentation() async throws {
        let source = "# 桜の見出し\n\n本文"
        let coordinator = TextKitEditor.Coordinator { _ in Issue.record("Presentation must not publish new source.") }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let normalFont = try #require(view.font)
        let manager = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage?.textStorage)
        TextKitEditor.setFocusLayout(true, in: scrollView)
        let probe = FontNotificationProbe { TextKitEditor.setFocusLayout(false, in: scrollView) }
        let notifications = NotificationCenter.default
        notifications.addObserver(probe, selector: #selector(FontNotificationProbe.didEdit(_:)),
                                  name: NSTextStorage.didProcessEditingNotification, object: storage)
        defer { notifications.removeObserver(probe) }

        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        // Observe the layout request deferred until the synchronous attribute edit unwinds.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(probe.triggered)
        #expect(view.font == normalFont)
        expectHeadingBodyFont(in: storage, baseFont: normalFont)
        var hasMarkerColor = false
        manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attributes, _ in
            hasMarkerColor = hasMarkerColor || attributes[.foregroundColor] as? NSColor == .secondaryLabelColor
            return true
        }
        #expect(!hasMarkerColor)
        #expect(view.string.utf8.elementsEqual(source.utf8))
    }

    @Test
    func headingFontRemovalRejectsAnEditWithAChangedSelectionAndRestoresPresentation() async throws {
        let source = "# 桜の見出し\n\n本文"
        let coordinator = TextKitEditor.Coordinator { _ in Issue.record("The obsolete edit must not be published.") }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let storage = try #require(view.textContentStorage?.textStorage)
        let baseFont = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let body = NSRange(location: 2, length: "桜の見出し".utf16.count)
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        expectHeadingBodyFont(in: storage, baseFont: baseFont, body: body)
        view.setSelectedRange(body)
        let movedSelection = NSRange(location: source.utf16.count, length: 0)
        let probe = FontNotificationProbe { view.setSelectedRange(movedSelection) }
        let notifications = NotificationCenter.default
        notifications.addObserver(probe, selector: #selector(FontNotificationProbe.didEdit(_:)),
                                  name: NSTextStorage.didProcessEditingNotification, object: storage)
        defer { notifications.removeObserver(probe) }

        view.insertText("別の本文", replacementRange: implicitRange)
        #expect(probe.triggered)
        #expect(view.selectedRange() == movedSelection)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        expectHeadingBodyFont(in: storage, baseFont: baseFont, body: body)
    }

    @Test
    func headingFontRemovalRechecksUndoPermissionAfterTheSynchronousNotification() async throws {
        let source = "# 桜の見出し\n\n本文"
        let policy = EditPolicy()
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator(canEdit: { policy.permitsEdits }) { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isFocusLayout: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let undo = try #require(view.undoManager)
        let storage = try #require(view.textContentStorage?.textStorage)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        view.insertText("。", replacementRange: NSRange(location: source.utf16.count, length: 0))
        view.breakUndoCoalescing()
        undo.endUndoGrouping()
        await TextKitEditor.waitForFocusMarkerUpdate(in: scrollView)
        try #require(undo.canUndo)
        let probe = FontNotificationProbe { policy.permitsEdits = false }
        let notifications = NotificationCenter.default
        notifications.addObserver(probe, selector: #selector(FontNotificationProbe.didEdit(_:)),
                                  name: NSTextStorage.didProcessEditingNotification, object: storage)
        defer { notifications.removeObserver(probe) }

        undo.undo()
        #expect(probe.triggered)
        let edited = source + "。"
        #expect(view.string.utf8.elementsEqual(edited.utf8))
        #expect(reported == [edited])
        policy.permitsEdits = true
        try #require(undo.canUndo)
        undo.undo()
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(reported == [edited, source])
    }

    @Test
    func focusLayoutUsesTheCurrentFontForRestoredAndNewTextInTheMiddle() throws {
        let source = "最初の行\r\nもと👩‍💻\n次の行"
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: nil)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let storage = try #require(textView.textContentStorage?.textStorage)
        let undo = try #require(textView.undoManager)
        let normalFont = try #require(textView.font)
        let middle = NSRange(location: "最初の行\r\n".utf16.count, length: "もと👩‍💻".utf16.count)
        let replacement = "別の本文"
        textView.insertText(replacement, replacementRange: middle)
        try #require(undo.canUndo)

        TextKitEditor.setFocusLayout(true, in: scrollView)
        let readingFont = try #require(textView.font)
        try #require(readingFont != normalFont)
        undo.undo()
        #expect(textView.string.utf8.elementsEqual(source.utf8))
        #expect(storage.attribute(.font, at: middle.location, effectiveRange: nil) as? NSFont == readingFont)

        TextKitEditor.setFocusLayout(false, in: scrollView)
        try #require(undo.canRedo)
        undo.redo()
        #expect(textView.string.utf8.elementsEqual("最初の行\r\n別の本文\n次の行".utf8))
        #expect(storage.attribute(.font, at: middle.location, effectiveRange: nil) as? NSFont == normalFont)
        let insertion = NSRange(location: middle.location + replacement.utf16.count, length: 0)
        textView.setSelectedRange(insertion)
        textView.insertText("追記", replacementRange: implicitRange)
        #expect(textView.string.utf8.elementsEqual("最初の行\r\n別の本文追記\n次の行".utf8))
        #expect(storage.attribute(.font, at: insertion.location, effectiveRange: nil) as? NSFont == normalFont)
    }

    @Test(arguments: [true, false])
    func focusLayoutWaitsForMarkedTextToCommitOrCancel(commits: Bool) throws {
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: "# ", isFocusLayout: !commits, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        resizeEditor(scrollView, width: 1500)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let layoutManager = try #require(textView.textLayoutManager)
        let container = try #require(textView.textContainer)
        let originalInset = textView.textContainerInset
        let originalFont = try #require(textView.font)
        #expect((originalInset.width > 24) == !commits)
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        setMarkedText("かな", in: textView)
        try #require(textView.hasMarkedText())
        let markedRange = textView.markedRange()
        let markedSelection = textView.selectedRange()

        resizeEditor(scrollView, width: 450)
        #expect(textView.textContainerInset == originalInset, "Resize must not change insets during composition.")
        #expect(container.size.width - 2 * container.lineFragmentPadding >= 120,
                "The retained wide-window inset must still leave usable text width.")
        TextKitEditor.setFocusLayout(commits, in: scrollView)
        #expect(textView.textContainerInset == originalInset, "A mode toggle must not change insets during composition.")
        #expect(textView.font == originalFont, "A mode toggle must not change the font during composition.")
        resizeEditor(scrollView, width: 940)
        #expect(textView.textContainerInset == originalInset)
        #expect(textView.markedRange() == markedRange)
        #expect(textView.selectedRange() == markedSelection)
        #expect(textView.string == "# かな")
        #expect(events == [.composing(true)])

        if commits {
            textView.insertText("仮名", replacementRange: implicitRange)
            #expect(events == [.composing(true), .source("# 仮名"), .composing(false)])
            let committedFont = try #require(textView.font)
            #expect(committedFont.pointSize > originalFont.pointSize)
            #expect(textView.textContentStorage?.textStorage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont == committedFont)
            let actualTextWidth = container.size.width - 2 * container.lineFragmentPadding
            #expect(abs(actualTextWidth - 720) <= 1)
        } else {
            setMarkedText("", in: textView)
            textView.unmarkText()
            #expect(textView.string.utf8.elementsEqual("# ".utf8))
            #expect(events == [.composing(true), .composing(false)])
            #expect(textView.textContainerInset == NSSize(width: 24, height: 22))
            #expect((textView.font?.pointSize ?? .infinity) < originalFont.pointSize)
        }
        #expect(textView.hasMarkedText() == false)
        #expect(textView.textLayoutManager === layoutManager)
    }

    @Test
    func pastesOnlyPlainTextAndDoesNotAcceptFileDrops() throws {
        let scrollView = TextKitEditor.makeScrollView(initialText: "", coordinator: nil)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.fileURL], owner: nil)
        pasteboard.setString("file:///synthetic/example.md", forType: .fileURL)
        #expect(textView.readSelection(from: pasteboard, type: .fileURL) == false)
        #expect(textView.readSelection(from: pasteboard) == false)
        #expect(textView.string.isEmpty)
        #expect(textView.acceptableDragTypes.isEmpty)

        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString("# 原文", forType: .string)
        #expect(textView.readSelection(from: pasteboard))
        #expect(textView.string == "# 原文")
    }

    @Test(arguments: [false, true])
    func pasteChecksTheResultingParagraphAndLineLimits(tooManyLines: Bool) throws {
        let source = tooManyLines ? String(repeating: "\n", count: 99_998) + "\r" : String(repeating: "x", count: 65_535)
        let rejected = tooManyLines ? "x\n" : "日本"
        // An LF adjoining the existing CR completes a CRLF, not another line.
        let accepted = tooManyLines ? "\n" : "y"
        var reported: [String] = []
        var rejections: [EditorSourceAdmission.Rejection] = []
        let coordinator = TextKitEditor(initialText: source) { reported.append($0) }
            .onNativeEditLimitExceeded { rejections.append($0) }
            .makeCoordinator()
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let undo = try #require(view.undoManager)
        let selection = NSRange(location: source.utf16.count, length: 0)
        view.setSelectedRange(selection)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try #require(pasteboard.setString(rejected, forType: .string))

        #expect(view.readSelection(from: pasteboard) == false)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.selectedRange() == selection)
        #expect(reported.isEmpty)
        #expect(!undo.canUndo)
        #expect(rejections == [tooManyLines ? .tooManyLines : .paragraphTooLong])

        pasteboard.clearContents()
        try #require(pasteboard.setString(accepted, forType: .string))
        #expect(view.readSelection(from: pasteboard))
        #expect(view.string.utf8.elementsEqual((source + accepted).utf8))
        #expect(reported.count == 1)
        #expect(undo.canUndo)
        undo.undo()
        #expect(view.string.utf8.elementsEqual(source.utf8))
    }

    @Test
    func pasteDoesNotPartiallyReplaceMultipleSelections() throws {
        let source = String(repeating: "x", count: 65_534)
        var rejections: [EditorSourceAdmission.Rejection] = []
        var reported: [String] = []
        let coordinator = TextKitEditor(initialText: source) { reported.append($0) }
            .onNativeEditLimitExceeded { rejections.append($0) }
            .makeCoordinator()
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let ranges = [NSValue(range: NSRange(location: 1, length: 1)),
                      NSValue(range: NSRange(location: 4, length: 1))]
        view.selectedRanges = ranges
        try #require(view.selectedRanges == ranges)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try #require(pasteboard.setString("yyy", forType: .string))
        #expect(view.readSelection(from: pasteboard) == false)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.selectedRanges == ranges)
        #expect(reported.isEmpty)
        #expect(view.undoManager?.canUndo == false)
        #expect(rejections.isEmpty)
    }

    @Test
    func pasteDoesNotCommitOrReplaceMarkedText() throws {
        let coordinator = TextKitEditor.Coordinator { _ in }
        let scrollView = TextKitEditor.makeScrollView(initialText: "原文", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        setMarkedText("候補", in: view)
        let source = view.string
        let marked = view.markedRange()
        let selection = view.selectedRange()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try #require(pasteboard.setString("貼り付け", forType: .string))
        try #require(view.hasMarkedText())
        #expect(view.readSelection(from: pasteboard) == false)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.markedRange() == marked)
        #expect(view.selectedRange() == selection)
    }

    @Test
    func typingRefusesAnOversizedParagraphButAllowsTheBoundaryAndUndo() async throws {
        let source = String(repeating: "x", count: EditorSourceAdmission.maximumParagraphBytes - 1)
        var reported: [String] = []
        var rejections: [EditorSourceAdmission.Rejection] = []
        let coordinator = TextKitEditor(initialText: source) { reported.append($0) }
            .onNativeEditLimitExceeded { rejections.append($0) }
            .makeCoordinator()
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let undo = try #require(view.undoManager)
        let selection = NSRange(location: source.utf16.count, length: 0)
        view.setSelectedRange(selection)

        view.insertText("日", replacementRange: implicitRange)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.selectedRange() == selection)
        #expect(reported.isEmpty)
        #expect(!undo.canUndo)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(rejections == [.paragraphTooLong])

        view.insertText("a", replacementRange: implicitRange)
        #expect(reported.count == 1)
        #expect(view.string.utf8.elementsEqual((source + "a").utf8))
        try #require(undo.canUndo)
        undo.undo()
        #expect(view.string.utf8.elementsEqual(source.utf8))
    }

    @Test(arguments: [false, true])
    func oversizedCompositionPreservesTheCurrentCandidate(usesExplicitRange: Bool) async throws {
        let source = String(repeating: "x", count: EditorSourceAdmission.maximumParagraphBytes - 3)
        var events: [EditorEvent] = []
        var rejections: [EditorSourceAdmission.Rejection] = []
        let coordinator = TextKitEditor(initialText: source, onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }.onNativeEditLimitExceeded { rejections.append($0) }.makeCoordinator()
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let undo = try #require(view.undoManager)
        let end = NSRange(location: source.utf16.count, length: 0)
        view.setSelectedRange(end)
        let startRange = usesExplicitRange ? end : implicitRange
        let oversized = NSAttributedString(string: "日本")

        view.setMarkedText(oversized, selectedRange: NSRange(location: 2, length: 0), replacementRange: startRange)
        try #require(!view.hasMarkedText())
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.selectedRange() == end)
        #expect(events.isEmpty)
        #expect(!undo.canUndo)
        await nextMainQueueTurn()
        #expect(rejections == [.paragraphTooLong])

        setMarkedText("日", in: view)
        try #require(view.hasMarkedText())
        let marked = view.markedRange()
        let selection = view.selectedRange()
        let markedSource = source + "日"
        // In this AppKit view the explicit replacement is a storage range,
        // which can differ from both the marked range and the caret.
        let updateRange = usesExplicitRange ? NSRange(location: 2, length: 1) : implicitRange
        view.setMarkedText(oversized, selectedRange: NSRange(location: 2, length: 0), replacementRange: updateRange)
        try #require(view.hasMarkedText())
        #expect(view.markedRange() == marked)
        #expect(view.selectedRange() == selection)
        #expect(view.string.utf8.elementsEqual(markedSource.utf8))
        #expect(events == [.composing(true)])
        await nextMainQueueTurn()
        #expect(rejections == [.paragraphTooLong, .paragraphTooLong])

        view.insertText(oversized, replacementRange: updateRange)
        try #require(view.hasMarkedText())
        #expect(view.markedRange() == marked)
        #expect(view.selectedRange() == selection)
        #expect(view.string.utf8.elementsEqual(markedSource.utf8))
        #expect(events == [.composing(true)])
        await nextMainQueueTurn()
        #expect(rejections == [.paragraphTooLong, .paragraphTooLong, .paragraphTooLong])

        view.insertText("本", replacementRange: implicitRange)
        let committed = source + "本"
        #expect(!view.hasMarkedText())
        #expect(view.string.utf8.elementsEqual(committed.utf8))
        #expect(events == [.composing(true), .source(committed), .composing(false)])
        try #require(undo.canUndo)
        undo.undo()
        #expect(view.string.utf8.elementsEqual(source.utf8))
        undo.redo()
        #expect(view.string.utf8.elementsEqual(committed.utf8))
    }

    @Test(arguments: [false, true])
    func explicitCompositionRangeUsesItsOwnParagraph(commits: Bool) throws {
        let paragraph = String(repeating: "x", count: EditorSourceAdmission.maximumParagraphBytes - 1)
        let source = paragraph + "\nz"
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        setMarkedText("仮", in: view)
        try #require(view.hasMarkedText())
        let marked = view.markedRange()
        let explicitRange = NSRange(location: 0, length: 1)
        func replace(_ text: String) {
            if commits {
                view.insertText(text, replacementRange: explicitRange)
            } else {
                view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                                   replacementRange: explicitRange)
            }
        }

        // This replacement would fit in the marked paragraph, but not in the explicit destination.
        let proposed = view.shouldChangeText(in: explicitRange, replacementString: "日")
        #expect(!proposed)
        replace("日")
        #expect(view.markedRange() == marked)
        #expect(view.string.utf8.elementsEqual((source + "仮").utf8))
        #expect(events == [.composing(true)])

        replace("ab")
        #expect(view.hasMarkedText() != commits)
        let accepted = "ab" + String(source.dropFirst()) + "仮"
        #expect(view.string.utf8.elementsEqual(accepted.utf8))
        if !commits { view.unmarkText() }
        #expect(events == [.composing(true), .source(accepted), .composing(false)])
    }

    @Test
    func compositionCannotAddALineAtTheLimit() throws {
        let source = String(repeating: "\n", count: EditorSourceAdmission.maximumLineCount - 1)
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        setMarkedText("日", in: view)
        try #require(view.hasMarkedText())

        view.insertText("本\r\n", replacementRange: implicitRange)
        try #require(view.hasMarkedText())
        #expect(view.string.utf8.elementsEqual(("日" + source).utf8))
        #expect(events == [.composing(true)])
        setMarkedText("", in: view)
        #expect(!view.hasMarkedText())
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(events == [.composing(true), .composing(false)])
    }

    @Test
    func unmarkKeepsAnAdmittedParagraphSeparatorAndRejectsOverlongDeletion() throws {
        let half = String(repeating: "x", count: EditorSourceAdmission.maximumParagraphBytes / 2 + 1)
        let source = half + "\n" + half
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        view.setSelectedRange(NSRange(location: half.utf16.count, length: 1))
        setMarkedText("\r\n", in: view)
        try #require(view.hasMarkedText())
        let marked = view.markedRange()
        setMarkedText("", in: view)
        try #require(view.hasMarkedText())
        #expect(view.markedRange() == marked)
        #expect(reported.isEmpty)
        view.unmarkText()
        #expect(!view.hasMarkedText())
        let committed = half + "\r\n" + half
        #expect(view.string.utf8.elementsEqual(committed.utf8))
        #expect(reported == [committed])
    }

    private func nextMainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test
    func deletingANewlineDoesNotJoinOversizedParagraphs() throws {
        let half = String(repeating: "x", count: EditorSourceAdmission.maximumParagraphBytes / 2 + 1)
        let source = half + "\n" + half
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)
        let selection = NSRange(location: half.utf16.count + 1, length: 0)
        view.setSelectedRange(selection)

        view.deleteBackward(nil)
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(view.selectedRange() == selection)
        #expect(reported.isEmpty)
        #expect(view.undoManager?.canUndo == false)
    }

    @Test
    func typingDoesNotSplitACRLFAtTheLineLimit() throws {
        let source = String(repeating: "\n", count: EditorSourceAdmission.maximumLineCount - 2) + "\r\n"
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator); window.contentView = nil }
        let view = try #require(scrollView.documentView as? NSTextView)

        let end = NSRange(location: source.utf16.count, length: 0)
        view.setSelectedRange(end)
        view.insertNewline(nil)
        #expect(view.selectedRange() == end)
        #expect(view.undoManager?.canUndo == false)

        let seam = NSRange(location: end.location - 1, length: 0)
        #expect(!view.shouldChangeText(in: seam, replacementString: "a"))
        #expect(view.string.utf8.elementsEqual(source.utf8))
        #expect(reported.isEmpty)
    }

    @Test
    func nativeEditReportsLiteralMarkdownWithoutRecreatingTheBackend() throws {
        let markdown = "# 日本語 👩‍💻\n"
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: markdown, coordinator: coordinator)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textLayoutManager = try #require(textView.textLayoutManager)
        #expect(reported.isEmpty, "Seeding the editor must not notify the caller.")

        let insertion = "- \"literal\" -- `code`\n"
        textView.insertText(insertion, replacementRange: NSRange(location: markdown.utf16.count, length: 0))

        #expect(textView.string == markdown + insertion)
        #expect(reported == [markdown + insertion])
        #expect(textView.textLayoutManager === textLayoutManager)
    }

    @Test
    func nativeUndoAndRedoReportTheRestoredBuffer() throws {
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: "# 原稿", coordinator: coordinator)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let textLayoutManager = try #require(textView.textLayoutManager)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let undoManager = try #require(textView.undoManager)
        #expect(undoManager.canUndo == false, "Seeding must not register an undo operation.")

        textView.insertText("本文\n", replacementRange: NSRange(location: 0, length: 0))
        undoManager.undo()
        #expect(textView.string == "# 原稿")
        #expect(reported.last == "# 原稿")

        undoManager.redo()
        #expect(textView.string == "本文\n# 原稿")
        #expect(reported.last == "本文\n# 原稿")
        #expect(textView.textLayoutManager === textLayoutManager)
    }

    @Test
    func acceptsMarkedTextAndReportsTheCommittedResult() throws {
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: "# ", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let textLayoutManager = try #require(textView.textLayoutManager)
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        // Exercise native AppKit input methods, not a real keyboard/input source.
        setMarkedText("かな", in: textView)
        #expect(textView.hasMarkedText())
        #expect(textView.string == "# かな")
        #expect(events == [.composing(true)])
        setMarkedText("かなもの", in: textView)
        #expect(textView.hasMarkedText())
        #expect(textView.string == "# かなもの")
        #expect(events == [.composing(true)])

        textView.insertText("金物", replacementRange: implicitRange)
        #expect(textView.hasMarkedText() == false)
        #expect(textView.string == "# 金物")
        let committedEvents: [EditorEvent] = [.composing(true), .source("# 金物"), .composing(false)]
        #expect(events == committedEvents)
        #expect(textView.textLayoutManager === textLayoutManager)

        let undoManager = try #require(textView.undoManager)
        undoManager.undo()
        undoManager.redo()
        #expect(events == committedEvents + [.source("# "), .source("# 金物")])
    }

    @Test
    func aHeldUndoManagerDoesNotChangeMarkedText() throws {
        let original = "原稿"
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: original, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let undo = try #require(textView.undoManager)
        // Give typing and composition separate groups without relying on run-loop timing.
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        textView.insertText("新", replacementRange: NSRange(location: 0, length: 0))
        textView.breakUndoCoalescing()
        undo.endUndoGrouping()
        try #require(undo.canUndo)
        let committed = textView.string
        textView.setSelectedRange(NSRange(location: committed.utf16.count, length: 0))
        undo.beginUndoGrouping()
        defer { if undo.groupingLevel > 0 { undo.endUndoGrouping() } }
        setMarkedText("かな", in: textView)
        try #require(textView.hasMarkedText())
        let marked = textView.markedRange()
        let selection = textView.selectedRange()
        let compositionEvents = events
        #expect(compositionEvents.last == .composing(true))

        #expect(!undo.canUndo)
        #expect(!undo.canRedo)
        undo.redo()
        undo.undo()
        try #require(textView.hasMarkedText())
        #expect(textView.string == committed + "かな")
        #expect(textView.markedRange() == marked)
        #expect(textView.selectedRange() == selection)
        #expect(events == compositionEvents)

        textView.insertText("仮名", replacementRange: implicitRange)
        undo.endUndoGrouping()
        try #require(!textView.hasMarkedText())
        let updated = committed + "仮名"
        #expect(textView.string == updated)
        #expect(events == compositionEvents + [.source(updated), .composing(false)])
        try #require(undo.canUndo)
        undo.undo()
        #expect(textView.string == committed)
        try #require(undo.canRedo)
        undo.redo()
        #expect(textView.string == updated)
        #expect(events.suffix(2) == [.source(committed), .source(updated)])
    }

    @Test
    func unmarkCommitsTheExistingCharactersWithoutInsertingAgain() throws {
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: "", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)

        setMarkedText("候補", in: textView)
        #expect(textView.hasMarkedText())
        #expect(events == [.composing(true)])
        // AppKit can reprocess the same characters during unmark. Isolate the native
        // input hook so that publication cannot depend on any storage notification.
        let storage = try #require(textView.textContentStorage?.textStorage)
        NotificationCenter.default.removeObserver(
            coordinator, name: NSTextStorage.didProcessEditingNotification, object: storage
        )
        textView.unmarkText()

        #expect(textView.hasMarkedText() == false)
        #expect(textView.string == "候補")
        #expect(events == [.composing(true), .source("候補"), .composing(false)])
        textView.unmarkText()
        #expect(events == [.composing(true), .source("候補"), .composing(false)])
    }

    @Test
    func cancellingToOriginalBytesEndsCompositionWithoutPublishingSource() throws {
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: "# ", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        textView.setSelectedRange(NSRange(location: 2, length: 0))

        setMarkedText("仮", in: textView)
        #expect(textView.hasMarkedText())
        #expect(textView.string == "# 仮")
        // Model a cancellation that clears the marked insertion, not a real Escape key event.
        setMarkedText("", in: textView)
        textView.unmarkText()

        #expect(textView.hasMarkedText() == false)
        #expect(textView.string == "# ")
        #expect(events == [.composing(true), .composing(false)])
    }

    @Test
    func commitReportsCanonicallyEquivalentSourceWithDifferentBytes() throws {
        let initialText = "が"
        let replacement = "か\u{3099}"
        var reported: [[UInt8]] = []
        let coordinator = TextKitEditor.Coordinator { reported.append(Array($0.utf8)) }
        let scrollView = TextKitEditor.makeScrollView(initialText: initialText, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)

        textView.setSelectedRange(NSRange(location: 0, length: initialText.utf16.count))
        setMarkedText(replacement, in: textView)
        textView.unmarkText()

        #expect(reported == [Array(replacement.utf8)])
    }

    @Test
    func noEventsOutsideWindowOrAfterDismantling() throws {
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(onCompositionChange: { events.append(.composing($0)) }) {
            events.append(.source($0))
        }
        let scrollView = TextKitEditor.makeScrollView(initialText: "", coordinator: coordinator)
        let textView = try #require(scrollView.documentView as? NSTextView)

        setMarkedText("仮", in: textView)
        textView.unmarkText()
        #expect(events.isEmpty)

        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        textView.insertText("確定", replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
        #expect(events == [.source("確定")])
        window.contentView = nil
        #expect(textView.window == nil)
        setMarkedText("別", in: textView)
        textView.insertText("外", replacementRange: implicitRange)
        #expect(events == [.source("確定")])

        window.contentView = scrollView
        let sourceAtTeardown = textView.string
        let selection = NSRange(location: 0, length: 1)
        textView.setSelectedRange(selection)
        TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator)
        try #require(textView.window === window)
        #expect(!textView.shouldChangeText(in: selection, replacementString: "遅"))
        textView.delete(nil)
        #expect(textView.string == sourceAtTeardown)
        textView.insertText("遅", replacementRange: selection)
        #expect(textView.string == sourceAtTeardown)
        setMarkedText("仮", in: textView)
        #expect(!textView.hasMarkedText())
        textView.unmarkText()
        #expect(textView.string == sourceAtTeardown)
        #expect(textView.selectedRange() == selection)
        #expect(events == [.source("確定")])
    }

    @Test
    func switchingEditorsPreservesSelectionAndKeepsSeparateNativeUndoHistories() throws {
        var firstReported: [String] = []
        let firstCoordinator = TextKitEditor.Coordinator { firstReported.append($0) }
        let firstScroll = TextKitEditor.makeScrollView(initialText: "一", coordinator: firstCoordinator)
        let first = try #require(firstScroll.documentView as? NSTextView)
        var secondReported: [String] = []
        let secondCoordinator = TextKitEditor.Coordinator { secondReported.append($0) }
        let secondScroll = TextKitEditor.makeScrollView(initialText: "二", isActive: false, coordinator: secondCoordinator)
        let second = try #require(secondScroll.documentView as? NSTextView)
        let container = NSView()
        container.addSubview(firstScroll)
        container.addSubview(secondScroll)
        let window = makeWindow(containing: container)
        defer { window.contentView = nil }
        let firstUndo = try #require(first.undoManager)
        let secondUndo = try #require(second.undoManager)
        #expect(firstUndo !== secondUndo)
        #expect(window.firstResponder === first)
        #expect(second.isEditable == false)
        #expect(second.acceptsFirstResponder == false)

        first.insertText("稿", replacementRange: NSRange(location: 1, length: 0))
        let selection = NSRange(location: 0, length: 1)
        first.setSelectedRange(selection)
        #expect(secondUndo.canUndo == false)

        TextKitEditor.setActive(false, in: firstScroll)
        TextKitEditor.setActive(true, in: secondScroll)
        #expect(first.isEditable == false)
        #expect(first.acceptsFirstResponder == false)
        #expect(window.firstResponder === second)
        #expect(!firstUndo.canUndo)
        firstUndo.undo()
        #expect(first.string == "一稿")
        #expect(first.selectedRange() == selection)
        #expect(firstReported == ["一稿"])
        second.insertText("章", replacementRange: NSRange(location: 1, length: 0))
        secondUndo.undo()
        #expect(secondReported == ["二章", "二"])
        #expect(firstReported == ["一稿"])

        TextKitEditor.setActive(true, in: firstScroll)
        TextKitEditor.setActive(false, in: secondScroll)
        #expect(window.firstResponder === first)
        #expect(first.selectedRange() == selection)
        #expect(!secondUndo.canRedo)
        secondUndo.redo()
        #expect(second.string == "二")
        firstUndo.undo()
        firstUndo.redo()
        #expect(firstReported == ["一稿", "一", "一稿"])
        #expect(secondReported == ["二章", "二"])

        TextKitEditor.setActive(false, in: firstScroll)
        TextKitEditor.setActive(true, in: secondScroll)
        try #require(secondUndo.canRedo)
        secondUndo.redo()
        #expect(secondReported == ["二章", "二", "二章"])
    }

    @Test
    func aRetainedUndoManagerCannotEditADismantledEditor() throws {
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: "原稿", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let editor = try #require(scrollView.documentView as? NSTextView)
        let undo = try #require(editor.undoManager)
        editor.insertText("新", replacementRange: NSRange(location: 0, length: 0))
        try #require(undo.canUndo)
        let selection = editor.selectedRange()

        // Teardown can run before SwiftUI removes the native view from its window.
        TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator)
        try #require(editor.window === window)
        #expect(!undo.canUndo)
        undo.undo()
        #expect(editor.string == "新原稿")
        #expect(editor.selectedRange() == selection)
        #expect(reported == ["新原稿"])
    }

    @Test
    func readOnlyTextRetainsSelectionAndRejectsEdits() throws {
        let source = "# か\u{3099}\r\n原文\r末尾"
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, isReadOnly: true, coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let selection = NSRange(location: 0, length: 2)
        #expect(window.firstResponder === textView)
        #expect(textView.isSelectable)
        #expect(textView.isEditable == false)
        #expect(textView.undoManager == nil)
        textView.setSelectedRange(selection)

        textView.insertText("別の文字", replacementRange: selection)
        setMarkedText("候補", in: textView)
        textView.unmarkText()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("貼り付け", forType: .string)
        #expect(textView.readSelection(from: pasteboard, type: .string) == false)
        #expect(textView.selectedRange() == selection)
        #expect(textView.string.utf8.elementsEqual(source.utf8))
        #expect(reported.isEmpty)
    }

    @Test
    func editPolicyBlocksNewNativeMutationsWithoutUpdatingTheView() throws {
        let policy = EditPolicy()
        var events: [EditorEvent] = []
        let editor = TextKitEditor(initialText: "原稿", canEdit: { policy.permitsEdits }, onCompositionChange: {
            events.append(.composing($0))
        }) { events.append(.source($0)) }
        let coordinator = editor.makeCoordinator()
        let scrollView = TextKitEditor.makeScrollView(initialText: "原稿", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("貼り付け", forType: .string)
        let selection = NSRange(location: 0, length: 1)
        textView.setSelectedRange(selection)

        policy.permitsEdits = false
        #expect(textView.isEditable, "The representable has not received an update.")
        textView.insertText("別", replacementRange: selection)
        setMarkedText("候補", in: textView)
        #expect(textView.readSelection(from: pasteboard) == false)
        #expect(textView.shouldChangeText(in: selection, replacementString: "別") == false)
        textView.delete(nil)
        textView.deleteBackward(nil)
        textView.insertNewline(nil)
        #expect(textView.selectedRange() == selection)
        #expect(textView.hasMarkedText() == false)
        #expect(textView.string == "原稿")
        #expect(events.isEmpty)

        policy.permitsEdits = true
        textView.delete(nil)
        #expect(textView.string == "稿")
        #expect(events == [.source("稿")])
    }

    @Test
    func editPolicyPausesAnExistingNativeUndoHistoryWithoutClearingIt() throws {
        let policy = EditPolicy()
        var reported: [String] = []
        let coordinator = TextKitEditor.Coordinator(canEdit: { policy.permitsEdits }) { reported.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: "原稿", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let undoManager = try #require(textView.undoManager)
        textView.insertText("新", replacementRange: NSRange(location: 0, length: 0))
        try #require(undoManager.canUndo)

        policy.permitsEdits = false
        #expect(undoManager.canUndo == false)
        undoManager.undo() // Even a manager already obtained by the responder chain must check again.
        #expect(textView.string == "新原稿")
        #expect(reported == ["新原稿"])

        policy.permitsEdits = true
        undoManager.undo()
        #expect(textView.string == "原稿")
        try #require(undoManager.canRedo)
        policy.permitsEdits = false
        undoManager.redo()
        #expect(textView.string == "原稿")
        #expect(reported == ["新原稿", "原稿"])

        policy.permitsEdits = true
        undoManager.redo()
        #expect(textView.string == "新原稿")
        #expect(reported == ["新原稿", "原稿", "新原稿"])
    }

    @Test
    func editPolicyDoesNotDiscardMarkedTextOrHideACompletedEdit() throws {
        let policy = EditPolicy()
        var events: [EditorEvent] = []
        let coordinator = TextKitEditor.Coordinator(canEdit: { policy.permitsEdits }, onCompositionChange: {
            events.append(.composing($0))
        }) { events.append(.source($0)) }
        let scrollView = TextKitEditor.makeScrollView(initialText: "", coordinator: coordinator)
        let window = makeWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        setMarkedText("候補", in: textView)
        try #require(textView.hasMarkedText())

        // The app normally waits for composition to end before blocking edits.
        // If AppKit still unmarks existing text, the committed source must not be lost.
        policy.permitsEdits = false
        setMarkedText("別候補", in: textView)
        textView.insertText("別", replacementRange: implicitRange)
        #expect(textView.hasMarkedText())
        #expect(events == [.composing(true)])
        textView.unmarkText()
        #expect(textView.hasMarkedText() == false)
        #expect(textView.string == "候補")
        #expect(events == [.composing(true), .source("候補"), .composing(false)])
    }

    @Test(arguments: [false, true])
    func initialWorkspacePositionRestoresTheViewportIndependentlyOfTheSelection(inTopInset: Bool) throws {
        let source = "# 👩‍💻\r\n" + (0..<120).map { "段落 \($0) と本文\n" }.joined()
        let selection = inTopInset ? NSRange(location: source.utf16.count - 1, length: 0)
            : NSRange(location: 2, length: "👩‍💻".utf16.count)
        let documentID = UUID()
        let original = TextKitEditor.makeScrollView(initialText: source, documentID: documentID, coordinator: nil)
        let firstWindow = makeRevealWindow(containing: original)
        defer { firstWindow.contentView = nil }
        let text = try #require(original.documentView as? NSTextView)
        text.setSelectedRange(selection)
        if inTopInset {
            original.contentView.scroll(to: NSPoint(x: 0, y: 10))
            original.reflectScrolledClipView(original.contentView)
        } else {
            text.scrollRangeToVisible(NSRange(location: source.utf16.count / 2, length: 0))
        }
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let oldTop = original.documentVisibleRect.minY
        #expect(inTopInset ? (oldTop > 1 && oldTop < text.textContainerOrigin.y) : oldTop > 20)
        let position = try #require(TextKitEditor.captureResumePosition(in: firstWindow, documentID: documentID, source: source))
        #expect(TextKitEditor.captureResumePosition(in: firstWindow, documentID: UUID(), source: source) == nil)
        #expect(TextKitEditor.captureResumePosition(in: firstWindow, documentID: documentID, source: "別の版") == nil)

        let reopened = TextKitEditor.makeScrollView(initialText: source, documentID: UUID(), takeInitialPosition: { position },
                                                    coordinator: .init { _ in Issue.record("Resume must not edit.") })
        let nextWindow = makeRevealWindow(containing: reopened)
        defer { nextWindow.contentView = nil }
        reopened.layoutSubtreeIfNeeded()
        let restored = try #require(reopened.documentView as? NSTextView)
        #expect(restored.selectedRange() == selection)
        #expect(abs(reopened.documentVisibleRect.minY - oldTop) < 24)
        #expect(restored.string == source)
        #expect(restored.undoManager?.canUndo == false)

        restored.setSelectedRange(NSRange(location: 0, length: 0))
        reopened.needsLayout = true
        reopened.layoutSubtreeIfNeeded()
        #expect(restored.selectedRange() == NSRange(location: 0, length: 0), "Resize must not replay the saved selection.")
    }

    @Test
    func initialWorkspacePositionCannotOverrideANewSelectionBeforeFirstLayout() throws {
        let source = "# 原稿\n本文"
        let documentID = UUID()
        let original = TextKitEditor.makeScrollView(initialText: source, documentID: documentID, coordinator: nil)
        let firstWindow = makeRevealWindow(containing: original)
        defer { firstWindow.contentView = nil }
        let text = try #require(original.documentView as? NSTextView)
        text.setSelectedRange(NSRange(location: 2, length: 2))
        let saved = try #require(TextKitEditor.captureResumePosition(in: firstWindow, documentID: documentID, source: source))

        let reopened = TextKitEditor.makeScrollView(initialText: source, takeInitialPosition: { saved }, coordinator: nil)
        let target = try #require(reopened.documentView as? NSTextView)
        let newer = NSRange(location: 5, length: 0)
        try #require(target.selectedRange() != newer)
        target.setSelectedRange(newer)
        #expect(target.selectedRange() == newer)
        let nextWindow = makeRevealWindow(containing: reopened)
        defer { nextWindow.contentView = nil }
        reopened.layoutSubtreeIfNeeded()
        #expect(target.selectedRange() == newer)
    }

    @Test
    func revealUsesTheCurrentBufferWithoutEditingOrRegisteringUndo() async throws {
        let original = "# 👩‍💻\r\n" + String(repeating: "本文\n", count: 120)
        let insertion = "新\n"
        let edited = insertion + original
        let nearEnd = NSRange(location: edited.utf16.count - 3, length: 2)
        var request: NSRange? = nearEnd
        var received: [String] = []
        var reported: [String] = []
        let editor = TextKitEditor(initialText: original, revealSourceSelection: { source in
            guard let range = request else { return nil }
            request = nil
            received.append(source)
            return range
        }) { reported.append($0) }
        let coordinator = editor.makeCoordinator()
        let scrollView = TextKitEditor.makeScrollView(initialText: original, coordinator: coordinator)
        let window = makeRevealWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let textLayoutManager = try #require(textView.textLayoutManager)
        let undoManager = try #require(textView.undoManager)

        textView.insertText(insertion, replacementRange: NSRange(location: 0, length: 0))
        // A reveal must not claim first responder, even if the editor is the selected tab.
        window.makeFirstResponder(nil)
        let previousScrollOffset = scrollView.contentView.bounds.minY
        window.reportsKey = true
        postWindowAvailability(NSWindow.didBecomeKeyNotification, for: window)
        #expect(received.isEmpty, "AppKit transitions must finish before consuming a reveal.")
        await drainRevealChecks()

        #expect(received.map { Array($0.utf8) } == [Array(edited.utf8)])
        #expect(textView.selectedRange() == nearEnd)
        #expect(scrollView.contentView.bounds.minY > previousScrollOffset)
        #expect(textView.string.utf8.elementsEqual(edited.utf8))
        #expect(reported == [edited])
        #expect(window.firstResponder === window)
        undoManager.undo()
        #expect(textView.string == original)
        #expect(undoManager.canRedo)

        // Revealing the end of the original must neither add undo nor clear redo.
        request = NSRange(location: original.utf16.count, length: 0)
        coordinator.scheduleSourceReveal()
        await drainRevealChecks()
        #expect(textView.selectedRange() == NSRange(location: original.utf16.count, length: 0))
        #expect(undoManager.canUndo == false)
        #expect(undoManager.canRedo)
        #expect(reported == [edited, original])
        #expect(textView.textLayoutManager === textLayoutManager)
    }

    @Test(arguments: [true, false])
    func revealWaitsForBothSheetEndAndKeyWindow(sheetEndsFirst: Bool) async throws {
        var attempts = 0
        let coordinator = TextKitEditor.Coordinator(focusesSourceReveal: true, revealSourceSelection: { _ in
            attempts += 1
            return NSRange(location: 2, length: 0)
        }) { _ in Issue.record("A reveal must not report an edit.") }
        let scrollView = TextKitEditor.makeScrollView(initialText: "原稿", isReadOnly: true, coordinator: coordinator)
        let window = makeRevealWindow(containing: scrollView)
        defer { window.contentView = nil }
        let unrelatedWindow = makeRevealWindow(containing: NSView())
        window.simulatedSheet = unrelatedWindow
        let textView = try #require(scrollView.documentView as? NSTextView)
        let selection = NSRange(location: 0, length: 1)
        textView.setSelectedRange(selection)
        // AppKit may return from a sheet without assigning focus to the newly selected editor.
        try #require(window.makeFirstResponder(nil))
        try #require(window.firstResponder !== textView)

        if sheetEndsFirst {
            window.simulatedSheet = nil
            postWindowAvailability(NSWindow.didEndSheetNotification, for: window)
        } else {
            window.reportsKey = true
            postWindowAvailability(NSWindow.didBecomeKeyNotification, for: window)
        }
        await drainRevealChecks()
        #expect(attempts == 0)
        #expect(textView.selectedRange() == selection)

        window.simulatedSheet = nil
        window.reportsKey = true
        let finalEvent = sheetEndsFirst ? NSWindow.didBecomeKeyNotification : NSWindow.didEndSheetNotification
        postWindowAvailability(finalEvent, for: unrelatedWindow)
        await drainRevealChecks()
        #expect(attempts == 0, "An unrelated window must not trigger a reveal.")
        #expect(textView.selectedRange() == selection)

        postWindowAvailability(finalEvent, for: window)
        await drainRevealChecks()
        #expect(attempts == 1)
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(window.firstResponder === textView)
        #expect(textView.isEditable == false)
    }

    @Test
    func inactiveLockedAndComposingEditorsDoNotConsumeRevealRequests() async throws {
        let policy = EditPolicy()
        var received: [String] = []
        let coordinator = TextKitEditor.Coordinator(canEdit: { policy.permitsEdits }, revealSourceSelection: { source in
            received.append(source)
            return NSRange(location: 0, length: 0)
        }) { _ in }
        let scrollView = TextKitEditor.makeScrollView(initialText: "原稿", isActive: false, coordinator: coordinator)
        let window = makeRevealWindow(containing: scrollView)
        defer { window.contentView = nil }
        window.reportsKey = true
        let textView = try #require(scrollView.documentView as? NSTextView)
        let selection = NSRange(location: 1, length: 0)
        textView.setSelectedRange(selection)

        coordinator.scheduleSourceReveal()
        await drainRevealChecks()
        #expect(received.isEmpty)
        #expect(textView.selectedRange() == selection)

        TextKitEditor.setActive(true, in: scrollView)
        policy.permitsEdits = false
        coordinator.scheduleSourceReveal()
        await drainRevealChecks()
        #expect(received.isEmpty)
        #expect(textView.selectedRange() == selection)

        policy.permitsEdits = true
        setMarkedText("候補", in: textView)
        try #require(textView.hasMarkedText())
        let markedSelection = textView.selectedRange()
        coordinator.scheduleSourceReveal()
        await drainRevealChecks()
        #expect(received.isEmpty)
        #expect(textView.hasMarkedText())
        #expect(textView.selectedRange() == markedSelection)

        textView.unmarkText()
        await drainRevealChecks()
        #expect(received == ["原候補稿"])
        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    @Test(arguments: [NSRange(location: -1, length: 0), NSRange(location: Int.max, length: 1),
                      NSRange(location: 2, length: 0), NSRange(location: 3, length: 0),
                      NSRange(location: 7, length: 0), NSRange(location: 9, length: 0),
                      NSRange(location: 12, length: 0), NSRange(location: 1, length: 2),
                      NSRange(location: 1, length: Int.max), NSRange(location: 1, length: -1)])
    func invalidOrNonBoundaryUTF16RangesDoNotChangeSelection(range: NSRange) async throws {
        // Offsets include a surrogate half, a ZWJ sequence, a combining mark and CRLF.
        let source = "a👩‍💻e\u{0301}\r\nz"
        var asked = false
        let coordinator = TextKitEditor.Coordinator(revealSourceSelection: { _ in
            asked = true
            return range
        }) { _ in Issue.record("A reveal must not report an edit.") }
        let scrollView = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        let window = makeRevealWindow(containing: scrollView)
        defer { window.contentView = nil }
        let textView = try #require(scrollView.documentView as? NSTextView)
        let selection = NSRange(location: 0, length: 1)
        textView.setSelectedRange(selection)
        window.reportsKey = true
        postWindowAvailability(NSWindow.didBecomeKeyNotification, for: window)
        await drainRevealChecks()

        #expect(asked)
        #expect(textView.selectedRange() == selection)
        #expect(textView.string.utf8.elementsEqual(source.utf8))
    }

    @Test(arguments: [false, true])
    func revealRechecksExactBytesAfterItsCallback(_ editsDuringCallback: Bool) async throws {
        let original = "# が\r\n続き"
        let revised = "# か\u{3099}\r\n続き"
        try #require(original == revised && !original.utf8.elementsEqual(revised.utf8))
        let target = NSRange(location: 0, length: 1)
        let originalSelection = NSRange(location: original.utf16.count, length: 0)
        let window = makeRevealWindow(containing: NSView())
        defer { window.contentView = nil }
        var requestedSource: String?
        var selectionAfterCallbackEdit: NSRange?
        var edits: [String] = []
        let coordinator = TextKitEditor.Coordinator(revealSourceSelection: { [weak window] source in
            requestedSource = source
            if editsDuringCallback, let nativeEditor = (window?.contentView as? NSScrollView)?.documentView as? NSTextView {
                nativeEditor.insertText("か\u{3099}", replacementRange: NSRange(location: 2, length: 1))
                selectionAfterCallbackEdit = nativeEditor.selectedRange()
            }
            return target
        }) { edits.append($0) }
        let scrollView = TextKitEditor.makeScrollView(initialText: original, coordinator: coordinator)
        scrollView.frame = window.contentLayoutRect
        window.contentView = scrollView
        let textView = try #require(scrollView.documentView as? NSTextView)
        textView.setSelectedRange(originalSelection)
        window.reportsKey = true
        postWindowAvailability(NSWindow.didBecomeKeyNotification, for: window)
        await drainRevealChecks()

        #expect(requestedSource?.utf8.elementsEqual(original.utf8) == true)
        if editsDuringCallback {
            let editedSelection = try #require(selectionAfterCallbackEdit)
            try #require(editedSelection != target)
            #expect(textView.selectedRange() == editedSelection)
            #expect(textView.string.utf8.elementsEqual(revised.utf8))
            #expect(edits.map { Array($0.utf8) } == [Array(revised.utf8)])
        } else {
            #expect(textView.selectedRange() == target)
            #expect(textView.string.utf8.elementsEqual(original.utf8))
            #expect(edits.isEmpty)
        }
    }

    @Test
    func dismantlingDropsAQueuedRevealAndStopsWindowObservation() async {
        let coordinator = TextKitEditor.Coordinator(revealSourceSelection: { _ in
            Issue.record("A dismantled editor must not consume a request.")
            return NSRange(location: 0, length: 0)
        }) { _ in }
        let scrollView = TextKitEditor.makeScrollView(initialText: "原稿", coordinator: coordinator)
        let window = makeRevealWindow(containing: scrollView)
        defer { window.contentView = nil }
        window.reportsKey = true
        postWindowAvailability(NSWindow.didBecomeKeyNotification, for: window)
        TextKitEditor.dismantleNSView(scrollView, coordinator: coordinator)
        postWindowAvailability(NSWindow.didEndSheetNotification, for: window)
        await drainRevealChecks()
    }

    @MainActor
    private final class HeadlessRevealWindow: NSWindow {
        var reportsKey = false
        var simulatedSheet: NSWindow?
        override var isKeyWindow: Bool { reportsKey }
        override var attachedSheet: NSWindow? { simulatedSheet }
    }

    private func makeRevealWindow(containing view: NSView) -> HeadlessRevealWindow {
        let frame = NSRect(x: 0, y: 0, width: 360, height: 240)
        let window = HeadlessRevealWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        view.frame = frame
        window.contentView = view
        return window
    }

    private func postWindowAvailability(_ name: Notification.Name, for window: NSWindow) {
        NotificationCenter.default.post(name: name, object: window)
    }

    private func drainRevealChecks() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor
    private final class EditPolicy {
        var permitsEdits = true
    }

    private func expectHeadingBodyFont(
        in storage: NSTextStorage, baseFont: NSFont, body: NSRange? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var enlarged: [Int] = []
        var neitherBaseNorLarger: [Int] = []
        for offset in 0..<storage.length {
            let font = storage.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
            if let font, font.pointSize > baseFont.pointSize {
                enlarged.append(offset)
            } else if font != baseFont {
                neitherBaseNorLarger.append(offset)
            }
        }
        let bodyOffsets = body.map { Array($0.location..<$0.upperBound) } ?? []
        #expect(enlarged == bodyOffsets, "Only the verified heading body should be enlarged.", sourceLocation: sourceLocation)
        #expect(neitherBaseNorLarger.isEmpty, "The base font should stay intact outside heading bodies.", sourceLocation: sourceLocation)
    }

    @MainActor
    private final class UndoReplayProbe: NSObject {
        private let onWillUndo: @MainActor () -> Void
        private(set) var calls = 0

        init(_ onWillUndo: @escaping @MainActor () -> Void) {
            self.onWillUndo = onWillUndo
        }

        @objc func willUndo(_ notification: Notification) {
            calls += 1
            onWillUndo()
        }
    }

    @MainActor
    private final class FontNotificationProbe: NSObject {
        private let onFontChange: @MainActor () -> Void
        private(set) var triggered = false

        init(_ onFontChange: @escaping @MainActor () -> Void) {
            self.onFontChange = onFontChange
        }

        @objc func didEdit(_ notification: Notification) {
            guard !triggered, let storage = notification.object as? NSTextStorage,
                  storage.editedMask == .editedAttributes else { return }
            triggered = true
            onFontChange()
        }
    }

    private enum EditorEvent: Equatable {
        case composing(Bool)
        case source(String)
    }

    private var implicitRange: NSRange { NSRange(location: NSNotFound, length: 0) }

    private func setMarkedText(_ text: String, in textView: NSTextView) {
        textView.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: implicitRange)
    }

    private func resizeEditor(_ scrollView: NSScrollView, width: CGFloat) {
        scrollView.setFrameSize(NSSize(width: width, height: 240))
        scrollView.layoutSubtreeIfNeeded()
    }

    private func makeWindow(containing view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        // Attach the editor to a responder chain without ever displaying the window.
        window.contentView = view
        return window
    }
}
