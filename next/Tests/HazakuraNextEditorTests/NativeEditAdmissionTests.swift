import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNextEditor

struct NativeEditAdmissionTests {
    @Test(arguments: ["\r", "\n", "\r\n", "\u{0085}", "\u{2028}", "\u{2029}"])
    func ordinaryInsertionRespectsSoftAndHardBreaks(_ separator: String) {
        let prefix = String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - separator.utf8.count)
        let source = prefix + separator
        let location = source.utf16.count
        let expected = EditorSourceAdmission.rejection(for: source + "日")
        let decision = NativeEditAdmission.check(source as NSString,
            ranges: [NSRange(location: location, length: 0)], replacements: ["日"], sourceIsAdmitted: true)
        switch decision {
        case .allowed: #expect(expected == nil)
        case .overLimit(let reason): #expect(expected == reason)
        case .invalidRanges: Issue.record("A valid insertion point was refused as an invalid range.")
        }
    }

    @Test
    func checksDisjointReplacementsTogetherAndInSourceOrder() {
        let source = String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - 1) as NSString
        let ranges = [NSRange(location: 10, length: 0), NSRange(location: 1, length: 0)]
        let decision = NativeEditAdmission.check(source, ranges: ranges, replacements: ["b", "c"],
                                                 sourceIsAdmitted: true)
        guard case .overLimit(.paragraphTooLong) = decision else {
            Issue.record("Two individually admissible insertions exceed the limit together.")
            return
        }
    }

    @Test
    func splitsAndJoinsShortParagraphsInTenMiBSource() throws {
        let paragraph = String(repeating: "界", count: 41) + "🙂\n"
        let source = String(repeating: paragraph, count: 81_920)
        let byteCount = source.utf8.count
        try #require(byteCount == 10 * 1024 * 1024)
        let admitted = try admittedSource(source)
        let paragraphLength = paragraph.utf16.count
        let midpoint = paragraphLength * 40_960
        expectEdit(in: admitted, range: NSRange(location: midpoint + 12, length: 0), replacement: "\n")
        expectEdit(in: admitted, range: NSRange(location: midpoint + paragraphLength - 1, length: 1), replacement: "")
    }

    @Test
    func refusesToSplitCRLFAtTheLineLimit() throws {
        let prefix = String(repeating: "行\n", count: EditorSourceAdmission.maximumLineCount - 2) + "前\r"
        let source = try admittedSource(prefix + "\n後")
        expectEdit(in: source, range: NSRange(location: prefix.utf16.count, length: 0), replacement: "間",
                   rejection: .tooManyLines)
    }

    @Test(arguments: ["", "\n\r"])
    func allowsFormingCRLFAcrossEditSeamsAtTheLineLimit(_ replacement: String) throws {
        let prefix = String(repeating: "行\n", count: EditorSourceAdmission.maximumLineCount - 3) + "前\r"
        let source = try admittedSource(prefix + "間\n後")
        // Deleting 間 joins the two original breaks; replacing it with LF+CR forms one CRLF at each seam.
        expectEdit(in: source, range: NSRange(location: prefix.utf16.count, length: 1), replacement: replacement)
    }

    @Test
    func countsTheFinalEmptyLineAtTheLimit() throws {
        let belowLimit = String(repeating: "行\n", count: EditorSourceAdmission.maximumLineCount - 2)
        let before = try admittedSource(belowLimit)
        expectEdit(in: before, range: NSRange(location: before.length, length: 0), replacement: "\n")

        let atLimit = try admittedSource(belowLimit + "\n")
        expectEdit(in: atLimit, range: NSRange(location: atLimit.length, length: 0), replacement: "\n",
                   rejection: .tooManyLines)
    }

    @Test(arguments: [0, 1])
    func deletingNewlineRespectsTheJoinedParagraphByteLimit(_ extraBytes: Int) throws {
        let repetitions = EditorSourceAdmission.maximumParagraphBytes / 8
        let left = String(repeating: "界a", count: repetitions)
        let right = String(repeating: "🙂", count: repetitions) + String(repeating: "b", count: extraBytes)
        let source = try admittedSource(left + "\n" + right)
        expectEdit(in: source, range: NSRange(location: left.utf16.count, length: 1), replacement: "",
                   rejection: extraBytes == 0 ? nil : .paragraphTooLong)
    }

    private func admittedSource(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> NSString {
        let rejection = EditorSourceAdmission.rejection(for: source)
        try #require(rejection == nil, sourceLocation: sourceLocation)
        return source as NSString
    }

    private func expectEdit(in source: NSString, range: NSRange, replacement: String,
                            rejection: EditorSourceAdmission.Rejection? = nil,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        let proposed = source.replacingCharacters(in: range, with: replacement)
        let canonical = EditorSourceAdmission.rejection(for: proposed)
        #expect(canonical == rejection, sourceLocation: sourceLocation)
        let decision = NativeEditAdmission.check(source, ranges: [range], replacements: [replacement],
                                                 sourceIsAdmitted: true)
        switch decision {
        case .allowed: #expect(canonical == nil, sourceLocation: sourceLocation)
        case .overLimit(let reason): #expect(canonical == reason, sourceLocation: sourceLocation)
        case .invalidRanges: Issue.record("A valid scalar-aligned edit was refused.", sourceLocation: sourceLocation)
        }
    }

    @Test
    func refusesARangeInsideASurrogatePair() {
        let source = "前🙂後" as NSString
        let decision = NativeEditAdmission.check(source,
            ranges: [NSRange(location: 2, length: 1)], replacements: [""], sourceIsAdmitted: true)
        guard case .invalidRanges = decision else {
            Issue.record("An edit must not split a Unicode scalar.")
            return
        }
    }

    @Test(arguments: [unichar(0xD800), unichar(0xDC00)])
    func countsUnpairedSurrogatesAsThreeUTF8BytesInLocalFallback(_ unpaired: unichar) {
        let prefix = String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - 4)
        let mutable = NSMutableString(string: prefix)
        var codeUnit = unpaired
        mutable.append(NSString(characters: &codeUnit, length: 1) as String)
        // prefix (limit - 4) + unpaired surrogate (3 bytes U+FFFD) = limit - 1 bytes.
        let end = NSRange(location: mutable.length, length: 0)
        guard case .allowed = NativeEditAdmission.check(mutable, ranges: [end], replacements: ["b"], sourceIsAdmitted: true) else {
            Issue.record("Expected 1-byte ASCII insertion to fit at limit.")
            return
        }
        guard case .overLimit(.paragraphTooLong) = NativeEditAdmission.check(mutable, ranges: [end], replacements: ["bc"], sourceIsAdmitted: true) else {
            Issue.record("Expected 2-byte insertion to exceed limit by 1 byte.")
            return
        }
    }
}
