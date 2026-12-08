import Foundation
@testable import HazakuraNextCore
import Testing

struct SourceSearchTests {
    @Test(arguments: ["", "a\rb", "a\nb", "a\r\nb", String(repeating: "é", count: 4_096) + "a"])
    func rejectsInvalidQueries(query: String) {
        #expect(SourceSearch.canSearch(query) == false)
        #expect(SourceSearch.search(query, in: query) == nil)
    }

    @Test func acceptsEightKiBOfJapaneseWithoutTrimming() throws {
        let query = " " + String(repeating: "あ", count: 2_730) + " "
        #expect(query.utf8.count == 8_192)
        #expect(SourceSearch.canSearch(query))
        #expect(SourceSearch.canUseReplacement(query))
        let result = try #require(SourceSearch.search(query, in: query))
        #expect(result.matches.map(\.range) == [NSRange(location: 0, length: query.utf16.count)])
    }

    @Test func distinguishesAnEmptyResultFromRejectedInput() throws {
        let result = try #require(SourceSearch.search("a", in: ""))
        #expect(result.matches.isEmpty)
        #expect(result.hasMore == false)
    }

    @Test(arguments: [
        ("a.*", "A.* ab a.*", NSRange(location: 7, length: 3)),
        ("  ", "a b  c", NSRange(location: 3, length: 2)),
        ("é", "e\u{0301} é", NSRange(location: 3, length: 1)),
        ("e\u{0301}", "é e\u{0301}", NSRange(location: 2, length: 2)),
        ("\u{2028}", "a\u{2028}b", NSRange(location: 1, length: 1)),
    ])
    func searchesCaseSensitivelyAndLiterally(query: String, source: String, expected: NSRange) throws {
        let result = try #require(SourceSearch.search(query, in: source))
        #expect(result.matches.map(\.range) == [expected])
        #expect(result.matches.map(\.line) == [1])
        #expect(result.hasMore == false)
    }

    @Test func reportsUTF16RangesAndMixedLineNumbersInDocumentOrder() throws {
        let source = "x\r\n😀x\rxe\u{0301}\u{2028}x\nx\r\r\nx"
        let result = try #require(SourceSearch.search("x", in: source))
        let offsets = [0, 5, 7, 11, 13, 17]
        #expect(result.matches.map(\.range) == offsets.map { NSRange(location: $0, length: 1) })
        #expect(result.matches.map(\.id) == offsets)
        #expect(result.matches.map(\.line) == [1, 2, 3, 3, 4, 6])
    }

    @Test func preservesOriginalOffsetsAndGraphemeBoundariesAcrossMixedLineEndings() throws {
        let query = "👩"
        // The ZWJ sequence, prepend, and combining mark each make one candidate invalid.
        let source = "👩‍💻\r\n👩\r\u{0600}👩 👩\n👩 👩\u{0301}"
        let result = try #require(SourceSearch.search(query, in: source, collectingDisplayRanges: true))
        #expect(result.matches.map(\.range) == [7, 14, 17].map { NSRange(location: $0, length: 2) })
        #expect(result.matches.map(\.line) == [2, 3, 4])
        #expect(result.displayUTF8Ranges == [13..<17, 25..<29, 30..<34])
        #expect(result.hasMore == false)

        let first = try #require(result.matches.first)
        let last = try #require(result.matches.last)
        #expect(SourceSearch.adjacentMatch(query, in: source, from: last.id, direction: .next) == first)
        #expect(SourceSearch.adjacentMatch(query, in: source, from: first.id, direction: .previous) == last)
    }

    @Test func validMatchesDoNotOverlap() throws {
        let result = try #require(SourceSearch.search("aa", in: "aaaaa"))
        #expect(result.matches.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)])
    }

    @Test func invalidCandidateDoesNotHideAnOverlappingValidMatch() throws {
        // U+0600 is a grapheme prepend; only the last two a's are separate graphemes.
        let result = try #require(SourceSearch.search("aa", in: "\u{0600}aaa"))
        #expect(result.matches.map(\.range) == [NSRange(location: 2, length: 2)])
    }

    @Test(arguments: [
        ("e", "e\u{0301} e", NSRange(location: 3, length: 1)),
        ("\u{0301}", "\u{0301} e\u{0301}", NSRange(location: 0, length: 1)),
        ("👩", "👩‍💻👩", NSRange(location: 5, length: 2)),
        ("🇯", "🇯🇵 🇯", NSRange(location: 5, length: 2)),
        ("👩‍💻", "👩 👩‍💻", NSRange(location: 3, length: 5)),
    ])
    func matchesOnlyWholeSourceGraphemes(query: String, source: String, expected: NSRange) throws {
        let result = try #require(SourceSearch.search(query, in: source))
        #expect(result.matches.map(\.range) == [expected])
        #expect(Range(expected, in: source) != nil)
    }

    @Test func onlyAnAdditionalValidMatchSetsHasMore() throws {
        let first64 = String(repeating: "a\r\n", count: 64)
        let invalidTail = String(repeating: "a\u{0301}\r", count: 100)
        let exact = try #require(SourceSearch.search("a", in: first64 + invalidTail))
        let overflow = try #require(SourceSearch.search("a", in: first64 + invalidTail + "a"))

        #expect(exact.matches.map(\.id) == (0..<64).map { $0 * 3 })
        #expect(exact.matches.map(\.line) == Array(1...64))
        #expect(exact.hasMore == false)
        #expect(overflow.matches == exact.matches)
        #expect(overflow.hasMore)
    }

    @Test func collectingReplacementMatchesDoesNotWidenTheListOrChangeMatching() throws {
        let valid = "花👩‍💻\r\n"
        let source = String(repeating: valid, count: 65) + "花\u{3099}"
        let standard = try #require(SourceSearch.search("花", in: source))
        let forReplacement = try #require(SourceSearch.search("花", in: source, collectingForReplacement: true))
        #expect(standard.matches.count == 64 && standard.hasMore && standard.allMatches == nil)
        #expect(forReplacement.matches == standard.matches && forReplacement.hasMore)
        let complete = try #require(forReplacement.allMatches)
        #expect(complete.count == 65)
        #expect(complete.last?.range == NSRange(location: 64 * valid.utf16.count, length: 1))
        #expect(complete.last?.line == 65)
    }

    @Test func adjacentNavigationSharesTheLiteralGraphemeAndNonOverlapRules() throws {
        let prefix = String(repeating: "👩‍💻 aa\r\n", count: 64)
        // The prepend makes the first candidate invalid, without hiding the last valid pair.
        let source = prefix + "\u{0600}aaa"
        let result = try #require(SourceSearch.search("aa", in: source))
        let lastListed = try #require(result.matches.last)
        let first = try #require(result.matches.first)
        let last = try #require(SourceSearch.adjacentMatch("aa", in: source, from: lastListed.id, direction: .next))
        #expect(result.matches.count == 64 && result.hasMore)
        #expect(last.range == NSRange(location: prefix.utf16.count + 2, length: 2))
        #expect(last.line == 65)
        #expect(SourceSearch.adjacentMatch("aa", in: source, from: last.id, direction: .next) == first)
        #expect(SourceSearch.adjacentMatch("aa", in: source, from: first.id, direction: .previous) == last)
        #expect(SourceSearch.adjacentMatch("aa", in: "aaa", from: 0, direction: .next) == nil)
    }

    @Test func manyInvalidCandidatesDoNotDistortTheFinalMatch() throws {
        let repetitions = 16_384
        let source = String(repeating: "e\u{0301}\r\n", count: repetitions) + "e"
        let result = try #require(SourceSearch.search("e", in: source))
        #expect(result.matches.map(\.range) == [NSRange(location: 4 * repetitions, length: 1)])
        #expect(result.matches.map(\.line) == [repetitions + 1])
        #expect(result.hasMore == false)
    }

    @Test func alreadyCancelledWorkerDoesNotReturnResults() async {
        await withDiscardingTaskGroup { group in
            group.cancelAll()
            group.addTask {
                #expect(SourceSearch.search("x", in: "x") == nil)
            }
        }
    }

    @Test func sourceLimitUsesUTF8BytesAndIncludesExactly16MiB() throws {
        let count = 5_592_405
        let source = String(repeating: "あ", count: count) + "x"
        try #require(source.utf8.count == 16 * 1024 * 1024)
        let result = try #require(SourceSearch.search("x", in: source))
        #expect(result.matches.map(\.range) == [NSRange(location: count, length: 1)])
        #expect(result.matches.map(\.line) == [1])
        #expect(SourceSearch.search("x", in: source + "x") == nil)
    }
}
