import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

struct BookReadingCursorTests {
    @Test func jumpsToTheLocalBlockInAnotherSection() async throws {
        let sections = try await makeSections()
        let result = try await MarkdownReaderSearch.searchBook("一致", in: sections)
        guard case .matches(let matches) = result else {
            Issue.record("Expected book search matches, got \(result)")
            return
        }
        let match = try #require(matches.last)
        var cursor = BookReadingCursor()
        let before = cursor
        #expect(before.sectionIndex == 0)
        #expect(before.blockIndex == nil)

        let jumped = cursor.jump(to: match, in: sections)

        #expect(jumped)
        #expect(cursor.sectionIndex == 2)
        #expect(cursor.blockIndex == 1)
        #expect(cursor.viewportID != before.viewportID)
        #expect(cursor.jumpID != before.jumpID)
    }

    @Test func sameLocalSearchBlockInAnotherSectionReplacesTheViewport() async throws {
        let sources: [MarkdownBookPreview.Source] = [
            .init(id: UUID(), title: "同名", text: "冒頭\n\n共通のしおり"),
            .init(id: UUID(), title: "同名", text: "別の冒頭\n\n共通のしおり"),
        ]
        let sections = try await MarkdownBookPreview.render(sources)
        let result = try await MarkdownReaderSearch.searchBook("共通のしおり", in: sections)
        guard case .matches(let matches) = result else {
            Issue.record("Expected book search matches, got \(result)")
            return
        }
        try #require(matches.map(\.blockIndex) == [1, 1])
        var cursor = BookReadingCursor()
        let firstJumped = cursor.jump(to: matches[0], in: sections)
        try #require(firstJumped)
        let previousViewport = cursor.viewportID
        let previousJump = cursor.jumpID

        let secondJumped = cursor.jump(to: matches[1], in: sections)
        try #require(secondJumped)
        #expect(cursor.sectionIndex == 1)
        #expect(cursor.blockIndex == 1)
        #expect(cursor.viewportID != previousViewport)
        #expect(cursor.jumpID != previousJump)
    }

    @Test func repeatsTheSameSearchJumpWithoutReplacingTheViewport() async throws {
        let sections = try await makeSections()
        let match = MarkdownReaderSearch.BookMatch(sectionID: sections[0].id, blockIndex: 0)
        var cursor = BookReadingCursor()
        let viewportID = cursor.viewportID
        let initialJumpID = cursor.jumpID
        let first = cursor.jump(to: match, in: sections)
        try #require(first)
        let firstJumpID = cursor.jumpID
        #expect(firstJumpID != initialJumpID)

        let repeated = cursor.jump(to: match, in: sections)

        #expect(repeated)
        #expect(cursor.sectionIndex == 0)
        #expect(cursor.blockIndex == 0)
        #expect(cursor.viewportID == viewportID)
        #expect(cursor.jumpID != firstJumpID)
    }

    @Test func movesToAnEmptySectionAndResetsTheAnchor() async throws {
        let sections = try await makeSections()
        var cursor = BookReadingCursor()
        let selected = cursor.setBlock(0, in: sections, viewportID: cursor.viewportID)
        try #require(selected)
        let before = cursor

        let moved = cursor.move(by: 1, in: sections)

        try #require(moved)
        #expect(cursor.sectionIndex == 1)
        #expect(cursor.blockIndex == nil)
        #expect(cursor.viewportID != before.viewportID)
        #expect(cursor.jumpID != before.jumpID)
        let empty = cursor
        let accepted = cursor.setBlock(0, in: sections, viewportID: empty.viewportID)
        #expect(accepted == false)
        expectUnchanged(cursor, from: empty)
    }

    @Test(arguments: [-3, 1, Int.max, Int.min])
    func rejectsAnOutOfBoundsOrOverflowingMove(_ delta: Int) async throws {
        let sections = try await makeSections()
        var cursor = BookReadingCursor()
        let match = MarkdownReaderSearch.BookMatch(sectionID: sections[2].id, blockIndex: 1)
        let jumped = cursor.jump(to: match, in: sections)
        try #require(jumped)
        let before = cursor

        let moved = cursor.move(by: delta, in: sections)

        #expect(moved == false)
        expectUnchanged(cursor, from: before)
    }

    @Test func rejectsSearchJumpsWithAnUnknownSectionOrInvalidLocalBlock() async throws {
        let sections = try await makeSections()
        var cursor = BookReadingCursor()
        let valid = MarkdownReaderSearch.BookMatch(sectionID: sections[2].id, blockIndex: 1)
        let jumped = cursor.jump(to: valid, in: sections)
        try #require(jumped)
        let before = cursor
        let invalid: [MarkdownReaderSearch.BookMatch] = [
            .init(sectionID: UUID(), blockIndex: 0),
            .init(sectionID: sections[0].id, blockIndex: 1),
            .init(sectionID: sections[1].id, blockIndex: 0),
            .init(sectionID: sections[2].id, blockIndex: -1),
        ]

        for match in invalid {
            let accepted = cursor.jump(to: match, in: sections)
            #expect(accepted == false, "Unexpectedly accepted \(match)")
            expectUnchanged(cursor, from: before)
        }
    }

    @Test func rejectsCallbacksFromDisplacedViewportsEvenAfterReturning() async throws {
        let sections = try await makeSections()
        var cursor = BookReadingCursor()
        let firstViewportID = cursor.viewportID
        let match = MarkdownReaderSearch.BookMatch(sectionID: sections[2].id, blockIndex: 1)
        let jumped = cursor.jump(to: match, in: sections)
        try #require(jumped)
        let before = cursor

        let staleAfterJump = cursor.setBlock(0, in: sections, viewportID: firstViewportID)
        #expect(staleAfterJump == false)
        expectUnchanged(cursor, from: before)

        let returned = cursor.move(by: -2, in: sections)
        try #require(returned)
        #expect(cursor.sectionIndex == 0)
        #expect(cursor.viewportID != firstViewportID)
        let afterReturn = cursor

        let staleAfterReturn = cursor.setBlock(0, in: sections, viewportID: firstViewportID)
        #expect(staleAfterReturn == false)
        expectUnchanged(cursor, from: afterReturn)
    }

    @Test func acceptsCurrentBlockSelectionAndReselectionButRejectsInvalidBlocks() async throws {
        let sections = try await makeSections()
        var cursor = BookReadingCursor()
        let viewportID = cursor.viewportID
        let initialJumpID = cursor.jumpID

        let selected = cursor.setBlock(0, in: sections, viewportID: viewportID)
        try #require(selected)
        let selectedJumpID = cursor.jumpID
        #expect(selectedJumpID != initialJumpID)
        #expect(cursor.blockIndex == 0)

        let reselected = cursor.setBlock(0, in: sections, viewportID: viewportID)
        #expect(reselected)
        #expect(cursor.blockIndex == 0)
        #expect(cursor.viewportID == viewportID)
        #expect(cursor.jumpID != selectedJumpID)
        let beforeInvalid = cursor

        for index in [-1, sections[0].blocks.count] {
            let accepted = cursor.setBlock(index, in: sections, viewportID: viewportID)
            #expect(accepted == false, "Unexpectedly accepted block index \(index)")
            expectUnchanged(cursor, from: beforeInvalid)
        }
    }

    private func makeSections() async throws -> [MarkdownBookPreview.Section] {
        try await MarkdownBookPreview.render([
            .init(id: UUID(), title: "同名の原稿", text: "一致"),
            .init(id: UUID(), title: "空の原稿", text: ""),
            .init(id: UUID(), title: "同名の原稿", text: "冒頭\n\n一致\n\n末尾"),
        ])
    }

    private func expectUnchanged(
        _ cursor: BookReadingCursor, from before: BookReadingCursor, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(cursor.sectionIndex == before.sectionIndex, sourceLocation: sourceLocation)
        #expect(cursor.blockIndex == before.blockIndex, sourceLocation: sourceLocation)
        #expect(cursor.viewportID == before.viewportID, sourceLocation: sourceLocation)
        #expect(cursor.jumpID == before.jumpID, sourceLocation: sourceLocation)
    }
}
