import HazakuraNextCore
import Testing

struct MarkdownListContinuationTests {
    @Test(arguments: [
        ("- 本文", "\n- "),
        (" + 本文", "\n + "),
        ("   * 本文", "\n   * "),
        ("2. 本文", "\n3. "),
        ("  9) 本文", "\n  10) "),
        ("999999998. 本文", "\n999999999. "),
        ("- [ ] 本文", "\n- [ ] "),
        ("+ [x] 本文", "\n+ [ ] "),
        (" * [X] 本文", "\n * [ ] "),
        ("5. [x] 本文", "\n6. [ ] "),
        ("  9) [X] 本文", "\n  10) [ ] "),
        ("- [x]ylophone", "\n- "),
        ("5. [x]ylophone", "\n6. "),
        ("- か", "\n- "),
        ("- 本文  ", "\n- "),
    ])
    func plansOnlyTheNextMarkerAtEndOfFile(line: String, expected: String) {
        #expect(MarkdownListContinuation.insertion(in: line, at: line.endIndex) == expected)
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func usesCurrentLineEndingAndLeavesTheOriginalBytesInPlace(newline: String) throws {
        let prefix = "前文" + (newline == "\n" ? "\r" : "\n") + "  + [X] か\u{3099} e\u{0301} 🧑🏽‍💻"
        let suffix = newline + "後文\r\n"
        let source = prefix + suffix
        let caret = source.index(source.endIndex, offsetBy: -suffix.count)
        let insertion = try #require(MarkdownListContinuation.insertion(in: source, at: caret))
        let expectedInsertion = newline + "  + [ ] "
        #expect(Array(insertion.utf8) == Array(expectedInsertion.utf8))

        var edited = source
        edited.insert(contentsOf: insertion, at: caret)
        #expect(Array(edited.utf8) == Array((prefix + expectedInsertion + suffix).utf8))
        let start = edited.index(edited.startIndex, offsetBy: prefix.count)
        let end = edited.index(start, offsetBy: expectedInsertion.count)
        edited.removeSubrange(start..<end)
        #expect(Array(edited.utf8) == Array(source.utf8))
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func usesNearestPriorLineEndingAtEndOfFile(newline: String) {
        let source = "前文\r\n空行の前" + newline + newline + "6) 本文"
        #expect(MarkdownListContinuation.insertion(in: source, at: source.endIndex) == newline + "7) ")
    }

    @Test(arguments: [
        "", "本文", "  本文", "> - 引用", "    - 入れ子", "\t- 入れ子", "- - 入れ子",
        "-", "- ", "+ \t", "* \u{3000}\u{00A0}", "-  本文", "-\t本文", "- \t本文",
        "- -", "- - -", "- --", "  * *\t*  ", "---",
        "- [ ]", "- [x] ", "- [X] \u{3000}", "- [x]\t本文", "- [ ]  本文",
        "1)", "1. ", "1.  本文", "999999999. 本文", "1000000000) 本文", "１. 本文", "2: 本文",
        "- 本文\n", "- 本文\r", "- 本文\r\n",
    ])
    func rejectsUnsupportedOrEmptyLineShapes(line: String) {
        #expect(MarkdownListContinuation.insertion(in: line, at: line.endIndex) == nil)
    }

    @Test func rejectsCaretBeforeTheEndOfTheLine() {
        let source = "- か\u{3099}本文\r\n後文"
        let caret = source.index(source.startIndex, offsetBy: 3)
        #expect(MarkdownListContinuation.insertion(in: source, at: caret) == nil)
    }

    @Test func boundsTheCurrentLineByUTF8BytesWithoutScanningPriorLines() {
        let limit = EditorSourceAdmission.maximumParagraphBytes
        let atLimit = "- " + String(repeating: "é", count: (limit - 2) / 2)
        let overLimit = atLimit + "a"
        #expect(MarkdownListContinuation.insertion(in: atLimit, at: atLimit.endIndex) == "\n- ")
        #expect(MarkdownListContinuation.insertion(in: overLimit, at: overLimit.endIndex) == nil)

        let source = overLimit + "\r\n+ 次の行"
        #expect(MarkdownListContinuation.insertion(in: source, at: source.endIndex) == "\r\n+ ")
    }
}
