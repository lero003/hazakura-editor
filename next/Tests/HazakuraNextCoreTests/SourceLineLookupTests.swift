import Foundation
import HazakuraNextCore
import Testing

struct SourceLineLookupTests {
    @Test(arguments: [("", 1), ("a\nb", 2), ("a\rb", 2), ("a\r\nb", 2),
                      ("\r\n甲👩‍💻\re\u{0301}\n\n😀\r\n尾\r", 7), ("a\u{2028}b\u{0085}c\u{2029}d", 1)])
    func displayedLineCountAgreesWithLineNavigation(source: String, expected: Int) {
        #expect(SourceLineLookup.lineCount(in: source) == expected)
        #expect(SourceLineLookup.utf16Offset(of: expected, in: source) != nil)
        #expect(SourceLineLookup.utf16Offset(of: expected + 1, in: source) == nil)
    }

    @Test(arguments: ["", "原稿👩‍💻"])
    func firstLineExistsWithoutATerminator(source: String) {
        #expect(SourceLineLookup.utf16Offset(of: 1, in: source) == 0)
        #expect(SourceLineLookup.utf16Offset(of: 2, in: source) == nil)
    }

    @Test func countsMixedTerminatorsAndUTF16CodeUnits() {
        let source = "\r\n甲👩‍💻\re\u{0301}\n\n😀\r\n尾"

        let offsets = (1...7).map { SourceLineLookup.utf16Offset(of: $0, in: source) }

        #expect(offsets == [0, 2, 9, 12, 13, 17, nil])
    }

    @Test func pairsCRLFOnlyInThatOrder() {
        let source = "\r\r\n\n\r"

        let offsets = (1...6).map { SourceLineLookup.utf16Offset(of: $0, in: source) }

        #expect(offsets == [0, 1, 3, 4, 5, nil])
    }

    @Test(arguments: [("\n", 3), ("\r", 3), ("\r\n", 4)])
    func trailingTerminatorCreatesAnEmptyLine(ending: String, offset: Int) {
        let source = "😀" + ending
        #expect(SourceLineLookup.utf16Offset(of: 2, in: source) == offset)
        #expect(SourceLineLookup.utf16Offset(of: 3, in: source) == nil)
    }

    @Test func doesNotSplitOnOtherWhitespaceOrUnicodeSeparators() {
        let source = "a\u{2028}b\u{2029}c\u{0085}d\u{000B}e\u{000C}f\t\u{3000}\n次"

        #expect(SourceLineLookup.utf16Offset(of: 2, in: source) == 14)
        #expect(SourceLineLookup.utf16Offset(of: 3, in: source) == nil)
    }

    @Test(arguments: [Int.min, -1, 0, 4, Int.max])
    func rejectsOutOfRangeLineNumbers(line: Int) {
        #expect(SourceLineLookup.utf16Offset(of: line, in: "甲\r\n乙\r\n") == nil)
    }

    @Test(arguments: [false, true])
    func lineOffsetsAgreeForSwiftAndFoundationText(_ bridgeFromFoundation: Bool) throws {
        let source = String(repeating: "行🌸\r\ne\u{0301}\r終\u{2028}\n", count: 1_000)
        let input: String
        if bridgeFromFoundation {
            let snapshot = try #require(NSMutableString(string: source).copy() as? NSString)
            input = snapshot as String
        } else {
            input = source
        }

        #expect(SourceLineLookup.utf16Offset(of: 1, in: input) == 0)
        #expect(SourceLineLookup.utf16Offset(of: 2, in: input) == 5)
        #expect(SourceLineLookup.utf16Offset(of: 3, in: input) == 8)
        #expect(SourceLineLookup.utf16Offset(of: 4, in: input) == 11)
        #expect(SourceLineLookup.lineCount(in: input) == 3_001)
        #expect(SourceLineLookup.utf16Offset(of: 3_001, in: input) == 11_000)
        #expect(SourceLineLookup.utf16Offset(of: 3_002, in: input) == nil)
    }

    @Test func findsLineStartsAcrossFoundationUTF16Blocks() throws {
        let source = [
            String(repeating: "甲", count: 4_095) + "\r\n", // CR and LF straddle 4,096.
            String(repeating: "乙", count: 4_094) + "\r", // CR before non-LF at 8,192.
            String(repeating: "丙", count: 4_095) + "😀\n", // Surrogate pair straddles 12,288.
            String(repeating: "丁", count: 4_093) + "\r", // EOF at 16,384, immediately after CR.
        ].joined()
        let units = Array(source.utf16)
        let input = NSString(characters: units, length: units.count) as String
        try #require(input.isContiguousUTF8 == false, "The fixture must exercise the NSString-backed path.")

        let offsets = (1...6).map { SourceLineLookup.utf16Offset(of: $0, in: input) }

        #expect(offsets == [0, 4_097, 8_192, 12_290, 16_384, nil])
        #expect(SourceLineLookup.lineCount(in: input) == 5)
        #expect(input.utf8.elementsEqual(source.utf8))
    }

    @Test func findsTheFinalLineAtTheWorkspaceSizeLimit() {
        let count = 1_048_576
        let source = String(repeating: "\r\n", count: count) // Exactly 2 MiB in UTF-8.

        #expect(SourceLineLookup.utf16Offset(of: count + 1, in: source) == 2 * count)
        #expect(SourceLineLookup.utf16Offset(of: count + 2, in: source) == nil)
    }
}
