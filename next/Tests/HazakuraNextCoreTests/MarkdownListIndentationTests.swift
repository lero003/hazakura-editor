import Foundation
import HazakuraNextCore
import Testing

struct MarkdownListIndentationTests {
    @Test(arguments: ["- 本文", "+ [ ] task", "* [x] task", "1. [X] task", "000000009) 本文", "999999999. 本文"])
    func changesExactlyTwoSpacesWithoutChangingTheMarker(item: String) throws {
        let source = "  " + item + "  \t"
        let increase = try #require(MarkdownListIndentation.increase.plan(in: source, at: source.endIndex))
        #expect(increase.range == NSRange(location: 0, length: source.utf16.count))
        #expect(increase.replacement.utf8.elementsEqual(("  " + source).utf8))
        #expect(increase.selectionInReplacement == NSRange(location: source.utf16.count + 2, length: 0))

        let decrease = try #require(MarkdownListIndentation.decrease.plan(in: source, at: source.endIndex))
        #expect(decrease.range == increase.range)
        #expect(decrease.replacement.utf8.elementsEqual((item + "  \t").utf8))
        #expect(decrease.selectionInReplacement == NSRange(location: source.utf16.count - 2, length: 0))
    }

    @Test(arguments: [0, 2, 4, 6, 8], MarkdownListIndentation.allCases)
    func allowsOnlyStepsThatStayWithinTheIndentationLevels(spaces: Int, direction: MarkdownListIndentation) throws {
        let item = "- 内容"
        let source = String(repeating: " ", count: spaces) + item
        let plan = direction.plan(in: source, at: source.startIndex)
        let next = spaces + (direction == .increase ? 2 : -2)
        if (0...8).contains(next) {
            let edit = try #require(plan)
            #expect(edit.replacement == String(repeating: " ", count: next) + item)
        } else {
            #expect(plan == nil)
        }
    }

    @Test(arguments: ["\n", "\r\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}"])
    func replacesOnlyTheCurrentLineAndMapsTheCaretInUTF16(newline: String) throws {
        let prefix = "前🦊文e\u{0301}" + newline
        let beforeCaret = "  003) [x] か\u{3099}🧑🏽‍💻"
        let afterCaret = "漢字e\u{0301}  "
        let suffix = newline + "- 後の行\r\n"
        let source = prefix + beforeCaret + afterCaret + suffix
        let caret = source.index(source.startIndex, offsetBy: (prefix + beforeCaret).count)
        let edit = try #require(MarkdownListIndentation.increase.plan(in: source, at: caret))
        #expect(edit.range == NSRange(location: prefix.utf16.count, length: (beforeCaret + afterCaret).utf16.count))
        #expect(edit.selectionInReplacement == NSRange(location: beforeCaret.utf16.count + 2, length: 0))

        let range = try #require(Range(edit.range, in: source))
        let selection = try #require(Range(edit.selectionInReplacement, in: edit.replacement))
        #expect(edit.replacement[..<selection.lowerBound].utf8.elementsEqual(("  " + beforeCaret).utf8))
        #expect(edit.replacement[selection.upperBound...].utf8.elementsEqual(afterCaret.utf8))
        var edited = source
        edited.replaceSubrange(range, with: edit.replacement)
        #expect(edited.utf8.elementsEqual((prefix + "  " + beforeCaret + afterCaret + suffix).utf8))
    }

    @Test func clampsTheCaretInRemovedIndentationToTheLineStart() throws {
        let source = "    - 本文"
        for (offset, expectedOffset) in [(0, 0), (1, 0), (2, 0), (3, 1), (4, 2)] {
            let caret = source.index(source.startIndex, offsetBy: offset)
            let edit = try #require(MarkdownListIndentation.decrease.plan(in: source, at: caret))
            #expect(edit.selectionInReplacement == NSRange(location: expectedOffset, length: 0))
        }
    }

    @Test func aCaretImmediatelyBeforeCRLFIsOnThePreviousLine() throws {
        let first = "- 一"
        let source = first + "\r\n+ 二\r\n"
        let beforeCRLF = source.index(source.startIndex, offsetBy: first.count)
        let edit = try #require(MarkdownListIndentation.increase.plan(in: source, at: beforeCRLF))
        #expect(edit.range == NSRange(location: 0, length: first.utf16.count))
        #expect(edit.replacement == "  " + first)
        #expect(edit.selectionInReplacement == NSRange(location: first.utf16.count + 2, length: 0))
        #expect(MarkdownListIndentation.increase.plan(in: source, at: source.endIndex) == nil)
    }

    @Test(arguments: [
        "", "普通の本文", "    ", "> - 引用", "```swift", "   - 奇数", "          - 上限外",
        "\t- タブ", " \t- 混在", "\u{3000}- 空白", "-", "- ", "* \u{3000}\u{00A0}",
        "-  本文", "-\t本文", "- \t本文", "- \u{3000}本文", "1.  本文", "1)\t本文",
        "- -", "- --", "  * *\t*  ", "- 1) 入れ子風", "1. + 入れ子風",
        "---", "1000000000) 本文", "１. 本文", "2: 本文",
    ], MarkdownListIndentation.allCases)
    func rejectsUnsupportedOrAmbiguousShapes(line: String, direction: MarkdownListIndentation) {
        #expect(direction.plan(in: line, at: line.endIndex) == nil)
    }

    @Test func boundsTheWholeCurrentLineByUTF8IncludingBothSidesOfTheCaret() throws {
        let limit = EditorSourceAdmission.maximumParagraphBytes
        let atLimit = "- " + String(repeating: "é", count: (limit - 2) / 2)
        let overLimit = atLimit + "a"
        let middle = atLimit.index(atLimit.startIndex, offsetBy: atLimit.count / 2)
        #expect(MarkdownListIndentation.increase.plan(in: atLimit, at: middle) != nil)
        #expect(MarkdownListIndentation.increase.plan(in: overLimit, at: middle) == nil)
        #expect(MarkdownListIndentation.increase.plan(in: overLimit, at: overLimit.startIndex) == nil)
        #expect(MarkdownListIndentation.increase.plan(in: overLimit, at: overLimit.endIndex) == nil)

        let source = overLimit + "\r\n+ 次の行\n" + overLimit
        let caret = source.index(source.startIndex, offsetBy: overLimit.count + 1)
        let edit = try #require(MarkdownListIndentation.increase.plan(in: source, at: caret))
        #expect(edit.range == NSRange(location: overLimit.utf16.count + 2, length: 5))
        #expect(edit.replacement == "  + 次の行")
    }
}
