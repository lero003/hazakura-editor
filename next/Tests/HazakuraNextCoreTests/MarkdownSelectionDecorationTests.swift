import Foundation
import HazakuraNextCore
import Testing

struct MarkdownSelectionDecorationTests {
    @Test(arguments: [(MarkdownSelectionDecoration.bold, "**"), (.italic, "*")])
    func emphasisPreservesUnicodeAndAllowsInteriorMarkers(
        decoration: MarkdownSelectionDecoration, marker: String
    ) throws {
        let payload = "か\u{3099} 🧑🏽‍💻 a*b _c_"
        let source = "前" + payload + "後"
        let edit = try #require(decoration.make(replacing: source.dropFirst().dropLast(), precededBy: "前", followedBy: "後"))
        try expectEdit(edit, payload: payload, replacement: marker + payload + marker, location: marker.utf16.count)
    }

    @Test(arguments: [MarkdownSelectionDecoration.bold, .italic], [
        (" a", nil, nil),
        ("a\t", nil, nil),
        ("\u{00A0}a", nil, nil),
        ("*a", nil, nil),
        ("a*", nil, nil),
        ("a", "*", nil),
        ("a", nil, "*"),
        ("a", "\\", nil),
    ] as [(String, Character?, Character?)])
    func emphasisPreservesConservativeEdgeRules(
        decoration: MarkdownSelectionDecoration, input: (String, Character?, Character?)
    ) {
        let (selection, preceding, following) = input
        #expect(decoration.make(replacing: selection[...], precededBy: preceding, followedBy: following) == nil)
    }

    @Test(arguments: [MarkdownSelectionDecoration.bold, .italic, .inlineCode], [
        "", "a\nb", "a\rb", "a\r\nb", "a\u{0085}b", "a\u{2028}b", "a\u{2029}b",
    ])
    func rejectsEmptyAndMultilineSelections(decoration: MarkdownSelectionDecoration, selection: String) {
        #expect(decoration.make(replacing: selection[...], precededBy: nil, followedBy: nil) == nil)
    }

    @Test(arguments: [
        ("[*_] & <b> #", "`[*_] & <b> #`", 1),
        ("か\u{3099} 🧑🏽‍💻", "`か\u{3099} 🧑🏽‍💻`", 1),
        ("a`b", "``a`b``", 2),
        ("a``b`c", "```a``b`c```", 3),
        ("a``\u{0301}b", "```a``\u{0301}b```", 3),
        ("`値", "`` `値 ``", 3),
        ("値`", "`` 値` ``", 3),
        ("``", "``` `` ```", 4),
        (" 値 ", "`  値  `", 2),
        (" 値", "` 値`", 1),
        ("値 ", "`値 `", 1),
        ("  ", "`  `", 1),
        ("\t値\t", "`\t値\t`", 1),
        (" \t ", "`  \t  `", 2),
        ("\u{00A0}値\u{00A0}", "`\u{00A0}値\u{00A0}`", 1),
    ])
    func codeUsesShortestFenceAndSelectsOnlyTheExactPayload(payload: String, replacement: String, location: Int) throws {
        let edit = try #require(MarkdownSelectionDecoration.inlineCode.make(replacing: payload[...], precededBy: nil, followedBy: nil))
        try expectEdit(edit, payload: payload, replacement: replacement, location: location)
        let parsed = try AttributedString(markdown: edit.replacement, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        #expect(Array(String(parsed.characters).utf8) == Array(payload.utf8))
        #expect(parsed.runs.allSatisfy { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    private static let unsafeCodeNeighbors: [(preceding: Character?, following: Character?)] = [
        ("`", nil), (nil, "`"), ("\\", nil), (nil, "`\u{0301}"),
    ]

    @Test(arguments: unsafeCodeNeighbors)
    func codeRejectsFencesThatCouldMergeOrBeEscaped(_ neighbors: (preceding: Character?, following: Character?)) {
        let edit = MarkdownSelectionDecoration.inlineCode.make(
            replacing: "本文"[...], precededBy: neighbors.preceding, followedBy: neighbors.following
        )
        #expect(edit == nil)
    }

    @Test func codeAcceptsA32TickFenceButRefusesLongerFences() throws {
        let payload = "a" + String(repeating: "`", count: 31) + "b"
        let fence = String(repeating: "`", count: 32)
        let edit = try #require(MarkdownSelectionDecoration.inlineCode.make(replacing: payload[...], precededBy: nil, followedBy: nil))
        try expectEdit(edit, payload: payload, replacement: fence + payload + fence, location: 32)
        let tooManyTicks = "a" + fence + "b"
        #expect(MarkdownSelectionDecoration.inlineCode.make(replacing: tooManyTicks[...], precededBy: nil, followedBy: nil) == nil)
    }

    @Test func selectionBudgetUsesTheExistingParagraphByteLimit() throws {
        let limit = EditorSourceAdmission.maximumParagraphBytes
        let payload = String(repeating: "é", count: limit / 2)
        let atLimit = try #require(MarkdownSelectionDecoration.bold.make(replacing: payload[...], precededBy: nil, followedBy: nil))
        #expect(atLimit.selectionInReplacement == NSRange(location: 2, length: limit / 2))
        let tooLong = payload + "a"
        #expect(MarkdownSelectionDecoration.inlineCode.make(replacing: tooLong[...], precededBy: nil, followedBy: nil) == nil)
    }

    private func expectEdit(
        _ edit: MarkdownSelectionDecoration.Edit, payload: String, replacement: String, location: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(Array(edit.replacement.utf8) == Array(replacement.utf8), sourceLocation: sourceLocation)
        #expect(edit.selectionInReplacement == NSRange(location: location, length: payload.utf16.count), sourceLocation: sourceLocation)
        let range = try #require(Range(edit.selectionInReplacement, in: edit.replacement), sourceLocation: sourceLocation)
        #expect(Array(edit.replacement[range].utf8) == Array(payload.utf8), sourceLocation: sourceLocation)
    }
}
