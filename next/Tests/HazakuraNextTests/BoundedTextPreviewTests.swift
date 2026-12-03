@testable import HazakuraNext
import Foundation
import Testing

struct BoundedTextPreviewTests {
    @Test func keepsAllBytesWhenLimitIsAnExactFit() {
        let source = "か\u{3099} 🌸"
        let preview = BoundedTextPreview(source: source, byteLimit: source.utf8.count)
        #expect(Data(preview.text.utf8) == Data(source.utf8))
        #expect(!preview.isTruncated)
    }

    @Test(arguments: ["か\u{3099}", "🇯🇵", "👩🏽‍💻", "\r\n"])
    func retainsOnlyCompleteCharactersAtEveryByteCut(_ character: String) {
        let source = "A" + character + "B"
        let completeCharacterEnd = 1 + character.utf8.count
        for limit in 1...completeCharacterEnd {
            let preview = BoundedTextPreview(source: source, byteLimit: limit)
            let expected = limit == completeCharacterEnd ? "A" + character : "A"
            #expect(preview.text.utf8.elementsEqual(expected.utf8), "Byte limit: \(limit)")
            #expect(preview.isTruncated)
        }
    }

    @Test func anOversizedFirstCharacterIsNotAnEmptySource() {
        let source = "か" + String(repeating: "\u{3099}", count: 1_024)
        let preview = BoundedTextPreview(source: source, byteLimit: 1_024)
        #expect(preview.text.isEmpty)
        #expect(preview.isTruncated)

        let empty = BoundedTextPreview(source: "", byteLimit: 1_024)
        #expect(empty.text.isEmpty)
        #expect(!empty.isTruncated)
    }

    @Test func pagingPreservesExactBytesAndStopsAtAnOversizedCharacter() throws {
        let limit = 1_024
        let expectedPages = [
            String(repeating: "桜", count: 341), // 1,023 bytes before the decomposed character.
            "か\u{3099}" + String(repeating: "原", count: 339), // 1,023 bytes before the ZWJ character.
            "👩🏽‍💻末尾の変更\r\n",
        ]
        let source = expectedPages.joined()
        var pageStart: String.Index?
        var reconstructed = Data()
        for (offset, expected) in expectedPages.enumerated() {
            let page = BoundedTextPreview(source: source, byteLimit: limit, startingAt: pageStart)
            #expect(page.text.utf8.count <= limit)
            #expect(page.text.utf8.elementsEqual(expected.utf8), "Unexpected bytes on page \(offset + 1)")
            reconstructed.append(contentsOf: page.text.utf8)
            if offset < expectedPages.count - 1 {
                let next = try #require(page.nextPageStart)
                try #require(next > (pageStart ?? source.startIndex))
                pageStart = next
            } else {
                #expect(page.nextPageStart == nil)
            }
        }
        #expect(reconstructed == Data(source.utf8))

        let oversized = "か" + String(repeating: "\u{3099}", count: limit)
        try #require(oversized.count == 1 && oversized.utf8.count > limit)
        let blockedSource = expectedPages[0] + oversized + "飛ばしてはいけない末尾"
        let first = BoundedTextPreview(source: blockedSource, byteLimit: limit)
        #expect(first.text.utf8.elementsEqual(expectedPages[0].utf8))
        let blockedStart = try #require(first.nextPageStart)
        try #require(blockedStart > blockedSource.startIndex)
        let blocked = BoundedTextPreview(source: blockedSource, byteLimit: limit, startingAt: blockedStart)
        #expect(blocked.text.isEmpty)
        #expect(blocked.isTruncated)
        #expect(blocked.nextPageStart == nil, "An oversized character must neither repeat the cursor nor skip text.")
    }

    @Test(arguments: [0, 1, 2, 3, 4, 5, 6])
    func dropsTheWholeScalarAtACut(_ limit: Int) {
        let preview = BoundedTextPreview(source: "A🌸B末", byteLimit: limit)
        let expected = switch limit {
        case 0: ""
        case 1...4: "A"
        case 5: "A🌸"
        default: "A🌸B"
        }
        #expect(Data(preview.text.utf8) == Data(expected.utf8))
        #expect(preview.isTruncated)
    }
}
