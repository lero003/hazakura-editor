import HazakuraNextCore
import Testing

struct EditorSourceAdmissionTests {
    @Test func limitsDecodedUTF8BytesPerLineNotFileBytesOrGraphemeCount() {
        let atLimit = String(repeating: "界", count: 21_845) + "x"
        #expect(EditorSourceAdmission.rejection(for: atLimit) == nil)
        #expect(EditorSourceAdmission.rejection(for: atLimit + "x") == .paragraphTooLong)
        let singleGrapheme = "e" + String(repeating: "\u{301}", count: 32_768)
        #expect(EditorSourceAdmission.rejection(for: singleGrapheme) == .paragraphTooLong)
    }

    @Test(arguments: ["\n", "\r", "\r\n"])
    func countsEmptyLastLineAndTreatsCRLFAsOneBoundary(ending: String) {
        let allowed = String(repeating: ending, count: 99_999)
        #expect(EditorSourceAdmission.rejection(for: allowed) == nil)
        #expect(EditorSourceAdmission.rejection(for: allowed + ending) == .tooManyLines)
    }

    @Test(arguments: ["\u{85}", "\u{2028}", "\u{2029}"])
    func countsUnicodeLineBoundariesEvenWhenMixedWithLF(ending: String) {
        let block = String(repeating: ending, count: 20_000) + "\n"
        #expect(EditorSourceAdmission.rejection(for: String(repeating: block, count: 4)) == nil)
        #expect(EditorSourceAdmission.rejection(for: String(repeating: block, count: 5)) == .tooManyLines)
    }

    @Test func onlyParagraphBreaksResetTheParagraphByteBudget() {
        let half = String(repeating: "x", count: 32_768)
        #expect(EditorSourceAdmission.rejection(for: half + "\u{2029}" + half) == nil)
        #expect(EditorSourceAdmission.rejection(for: half + "\u{2028}" + half) == .paragraphTooLong)
        #expect(EditorSourceAdmission.rejection(for: half + "\u{85}" + half) == .paragraphTooLong)
    }

    @Test func admitsMeasuredShortLineShapeAtTheFileByteLimit() {
        let source = String(repeating: String(repeating: "a", count: 127) + "\n", count: 81_920)
        #expect(source.utf8.count == 10 * 1024 * 1024)
        #expect(source.utf8.count == SelectedTextFile.byteLimit)
        #expect(EditorSourceAdmission.rejection(for: source) == nil)
    }
}
