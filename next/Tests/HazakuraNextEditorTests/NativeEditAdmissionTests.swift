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
    func refusesARangeInsideASurrogatePair() {
        let source = "前🙂後" as NSString
        let decision = NativeEditAdmission.check(source,
            ranges: [NSRange(location: 2, length: 1)], replacements: [""], sourceIsAdmitted: true)
        guard case .invalidRanges = decision else {
            Issue.record("An edit must not split a Unicode scalar.")
            return
        }
    }
}
