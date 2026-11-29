@testable import HazakuraNextCore
import Testing

struct MarkdownReadingAnchorTests {
    @Test func findsAnUnchangedHeadingAfterItsLineAndBlockNumbersMove() async throws {
        let before = try await render("# 桜\r\n\r\n本文")
        let after = try await render("追加📚\r\n\r\n## 前の章\r\n\r\n# 桜\r\n\r\n別の本文")
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: before))

        let relocated = try #require(anchor.resolve(in: after))
        #expect(relocated == 2)
        #expect(after[relocated].headingLocation?.line == 5)
    }

    @Test func refusesIdenticalHeadingsInEitherRevision() async throws {
        let unique = try await render("# 見出し\n\n本文")
        let duplicate = try await render("# 見出し\n\n本文\n\n# 見出し")
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: unique))
        try #require(duplicate.filter { $0.headingLocation != nil }.count == 2)

        #expect(MarkdownReadingAnchor.capture(blockIndex: 0, in: duplicate) == nil)
        #expect(MarkdownReadingAnchor.capture(blockIndex: 2, in: duplicate) == nil)
        #expect(anchor.resolve(in: duplicate) == nil)
    }

    @Test func renderedLabelAloneIsNotAnAnchor() async throws {
        let before = try await render("# [桜](https://example.invalid/first)")
        let after = try await render("# [桜](https://example.invalid/second)")
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: before))
        try #require(after.first?.headingLocation != nil)

        #expect(before.first?.runs == after.first?.runs)
        #expect(anchor.resolve(in: after) == nil)
    }

    @Test func multilineSetextAnchorIncludesAllPhysicalLinesAndItsUnderline() async throws {
        let before = try await render("桜の\n見出し\n====\n\n本文")
        let shifted = try await render("導入\n\n桜の\n見出し\n====\n\n本文")
        let changedTitle = try await render("桜の\n別の見出し\n====\n\n本文")
        let changedUnderline = try await render("桜の\n見出し\n=====\n\n本文")
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: before))
        try #require(changedTitle.first?.headingLocation != nil && changedUnderline.first?.headingLocation != nil)

        #expect(anchor.resolve(in: shifted) == 1)
        #expect(anchor.resolve(in: changedTitle) == nil)
        #expect(anchor.resolve(in: changedUnderline) == nil)
    }

    @Test func noAnchorForUnlocatedHeadingOrOtherBlocks() async throws {
        let blocks = try await render("本文\n\n# ![](https://example.invalid/image)\n\n~~~\n# 見出し\n~~~")
        let unavailableHeading = try #require(blocks.firstIndex { $0.kind == .heading(level: 1) })
        try #require(blocks[unavailableHeading].headingLocation == nil)
        for index in blocks.indices {
            #expect(MarkdownReadingAnchor.capture(blockIndex: index, in: blocks) == nil)
        }
        for invalid in [Int.min, -1, blocks.endIndex, Int.max] {
            #expect(MarkdownReadingAnchor.capture(blockIndex: invalid, in: blocks) == nil)
        }
    }

    @Test func anchorsAreOptInWithoutAffectingEditorJumpLocations() async throws {
        let source = "# 桜\n\n本文"
        let enabled = try await render(source)
        let defaults = try await MarkdownPreview.render(source)
        guard case .rendered(let ordinary) = defaults else { throw RenderUnavailable(reason: .parseFailed) }
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: enabled))
        try #require(enabled.first?.headingLocation != nil)
        #expect(ordinary.map(\.headingLocation) == enabled.map(\.headingLocation))
        #expect(MarkdownReadingAnchor.capture(blockIndex: 0, in: ordinary) == nil)
        #expect(anchor.resolve(in: ordinary) == nil)
    }

    @Test func doesNotResolveWhenASameLevelHeadingHasAnUnverifiedSpan() async throws {
        let verified = try await render("# 第一章\n\n桜\n====")
        let noBoundary = try await render("# 第一章\n桜\n====")
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: 1, in: verified))
        try #require(noBoundary.count == 2 && noBoundary[1].headingLocation != nil)
        let mixed = try await render("# 第一章\n別の見出し\n====\n\n桜\n====")
        try #require(mixed.count == 3 && mixed[2].headingLocation != nil)
        #expect(anchor.resolve(in: noBoundary) == nil)
        #expect(anchor.resolve(in: mixed) == nil)
        #expect(MarkdownReadingAnchor.capture(blockIndex: 2, in: mixed) == nil)
    }

    @Test func comparesSourceBytesWithoutNormalizingTextOrInternalLineEndings() async throws {
        let before = try await render("Café\n二行目\n====")
        let differentNormalization = try await render("Cafe\u{301}\n二行目\n====")
        let differentLineEndings = try await render("Café\r\n二行目\r\n====")
        let anchor = try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: before))
        try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: differentNormalization) != nil)
        try #require(MarkdownReadingAnchor.capture(blockIndex: 0, in: differentLineEndings) != nil)
        #expect(anchor.resolve(in: differentNormalization) == nil)
        #expect(anchor.resolve(in: differentLineEndings) == nil)
    }

    private func render(_ source: String) async throws -> [MarkdownPreview.Block] {
        switch try await MarkdownPreview.render(source, includesReadingAnchors: true) {
        case .rendered(let blocks): return blocks
        case .unavailable(let reason): throw RenderUnavailable(reason: reason)
        }
    }

    private struct RenderUnavailable: Error {
        let reason: MarkdownPreview.Limit
    }
}
