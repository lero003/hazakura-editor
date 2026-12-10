import HazakuraNextCore
import Testing

struct EditorSourceAdmissionTests {
    @Test func limitsDecodedUTF8BytesPerLineNotFileBytesOrGraphemeCount() {
        let limit = EditorSourceAdmission.maximumParagraphBytes
        let atLimit = String(repeating: "界", count: limit / 3) + String(repeating: "x", count: limit % 3)
        #expect(EditorSourceAdmission.rejection(for: atLimit) == nil)
        #expect(EditorSourceAdmission.rejection(for: atLimit + "x") == .paragraphTooLong)
        let singleGrapheme = "e" + String(repeating: "\u{301}", count: limit / 2)
        #expect(EditorSourceAdmission.rejection(for: singleGrapheme) == .paragraphTooLong)
    }

    @Test(arguments: ["\n", "\r", "\r\n"])
    func countsEmptyLastLineAndTreatsCRLFAsOneBoundary(ending: String) {
        let allowed = String(repeating: ending, count: EditorSourceAdmission.maximumLineCount - 1)
        #expect(EditorSourceAdmission.rejection(for: allowed) == nil)
        #expect(EditorSourceAdmission.rejection(for: allowed + ending) == .tooManyLines)
    }

    @Test(arguments: ["\u{85}", "\u{2028}", "\u{2029}"])
    func countsUnicodeLineBoundariesEvenWhenMixedWithLF(ending: String) {
        let perBlock = EditorSourceAdmission.maximumLineCount / 5
        let block = String(repeating: ending, count: perBlock - 1) + "\n"
        #expect(EditorSourceAdmission.rejection(for: String(repeating: block, count: 4)) == nil)
        #expect(EditorSourceAdmission.rejection(for: String(repeating: block, count: 5)) == .tooManyLines)
    }

    @Test func onlyParagraphBreaksResetTheParagraphByteBudget() {
        let half = String(repeating: "x", count: EditorSourceAdmission.maximumParagraphBytes / 2)
        #expect(EditorSourceAdmission.rejection(for: half + "\u{2029}" + half) == nil)
        #expect(EditorSourceAdmission.rejection(for: half + "\u{2028}" + half) == .paragraphTooLong)
        #expect(EditorSourceAdmission.rejection(for: half + "\u{85}" + half) == .paragraphTooLong)
    }

    @Test func admitsLargeSingleLineHTMLUpToParagraphLimit() {
        let chunk = "<section><p>Hello World 12345</p></section>"
        let count256K = (256 * 1024) / chunk.utf8.count
        let html256K = String(repeating: chunk, count: count256K)
        #expect(html256K.utf8.count > 64 * 1024)
        #expect(EditorSourceAdmission.rejection(for: html256K) == nil)

        let html1M = String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes)
        #expect(EditorSourceAdmission.rejection(for: html1M) == nil)
        #expect(EditorSourceAdmission.rejection(for: html1M + "a") == .paragraphTooLong)
    }

    @Test func admitsMeasuredShortLineShapeAtTheFileByteLimit() {
        let source = String(repeating: String(repeating: "a", count: 127) + "\n", count: 81_920)
        #expect(source.utf8.count == 10 * 1024 * 1024)
        #expect(source.utf8.count == SelectedTextFile.byteLimit)
        #expect(EditorSourceAdmission.rejection(for: source) == nil)
    }

    @Test func utf8FastPathMatchesScalarPriorityAcrossPartBoundaries() {
        let beforeCR = String(repeating: "\n", count: EditorSourceAdmission.maximumLineCount - 2) + "\r"
        let lf = "\n"
        #expect(EditorSourceAdmission.rejection(inParts: [beforeCR.unicodeScalars[...], lf.unicodeScalars[...]]) == nil)
        #expect(EditorSourceAdmission.rejection(inParts: [beforeCR.unicodeScalars[...], "x".unicodeScalars[...], lf.unicodeScalars[...]]) == .tooManyLines)

        // When a non-resetting soft break (NEL / LS) simultaneously hits both limits, line count wins.
        let nearLines = String(repeating: "\u{85}", count: EditorSourceAdmission.maximumLineCount - 1)
        let padBytes = EditorSourceAdmission.maximumParagraphBytes - nearLines.utf8.count
        let bothAtBoundary = nearLines + String(repeating: "a", count: padBytes)
        #expect(EditorSourceAdmission.rejection(for: bothAtBoundary) == nil)
        #expect(EditorSourceAdmission.rejection(for: bothAtBoundary + "\u{85}") == .tooManyLines)
        #expect(EditorSourceAdmission.rejection(for: bothAtBoundary + "\u{2028}") == .tooManyLines)
        #expect(EditorSourceAdmission.rejection(for: bothAtBoundary + "a") == .paragraphTooLong)
    }
}
